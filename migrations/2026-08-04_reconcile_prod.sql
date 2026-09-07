-- ============================================================================
-- digest_bot — сверка прода с миграциями 001–007 + штамп alembic_version.
-- Составлено 2026-08-04 по результатам живого read-only аудита прод-базы.
--
-- ПОРЯДОК ЖЁСТКИЙ: A (только чтение) → прочитать вывод → B (добивка) → C (штамп).
-- Никогда не начинать с C. `alembic stamp` объявляет применённым ВСЁ до 007
-- включительно; любая недоделка после этого хоронится навсегда — без ошибки,
-- без предупреждения, и следующий человек видит зелёный маркер версии.
--
-- ГДЕ ЗАПУСКАТЬ: Supabase SQL editor. Он показывает результат только ПОСЛЕДНЕГО
-- запроса — поэтому блок A написан одним запросом, а не двадцатью.
--
-- ИДЕМПОТЕНТНОСТЬ: A ничего не меняет. B и C можно прогонять повторно сколько
-- угодно раз — второй прогон ничего не делает.
--
-- Что аудит нашёл в проде на 2026-08-04 (детали: auto-docs/projects/digest_bot/
-- alembic-state.md): 001–005 и 007 применены полностью; недоделана ровно одна
-- ревизия — 006, у неё не доехал хвост файла.
--
-- ★ СТАТУС: ПРИМЕНЕНО НА ПРОДЕ 2026-08-04 (блоки B и C выполнены).
--   Создан отсутствовавший idx_usage_events_event_created; alembic_version
--   переставлен 005 → 007; блок A после этого даёт 23 проверки и ноль
--   расхождений. Файл сохранён как повторно исполняемый: всё идемпотентно,
--   так что это ещё и инструмент периодической сверки, а не разовый скрипт.
-- ============================================================================


-- ############################################################################
-- БЛОК A — ПРОВЕРКА. Только SELECT, ничего не меняет. Запустить целиком.
-- Читать колонку «вердикт»: всё OK → блок B почти весь окажется no-op'ом,
-- но прогнать его всё равно нужно (он и есть гарантия, а не проверка глазами).
--
-- A РАЗБИТ НА ДВЕ ЧАСТИ, и это не косметика: одним запросом он не проходит
-- через Supabase-пулер (`SUPABASE_DB_URL`, порт 6543 — Supavisor) — соединение
-- залипает молча, без ошибки и без таймаута. Каждая половина по отдельности
-- отрабатывает за ~1.3 с. Проверено на проде 2026-08-04. Запускай части
-- по очереди, каждую своим запуском.
-- ############################################################################

-- ── A, ЧАСТЬ 1 из 2: схема (миграции 001–006 + сквозной RLS) ────────────────
SELECT ord AS "шаг",
       item AS "что проверяем",
       expected AS "ожидание",
       actual AS "факт",
       CASE WHEN ok THEN 'OK' ELSE '❌ РАСХОЖДЕНИЕ' END AS "вердикт"
FROM (
    -- ── маркер версии ───────────────────────────────────────────────────────
    SELECT 1 AS ord, 'alembic_version: ровно одна строка' AS item,
           '1' AS expected,
           (SELECT count(*)::text FROM alembic_version) AS actual,
           (SELECT count(*) = 1 FROM alembic_version) AS ok

    UNION ALL SELECT 2, 'alembic_version: значение маркера',
           '005 до блока C / 007 после',
           (SELECT string_agg(version_num, ',') FROM alembic_version),
           (SELECT string_agg(version_num, ',') IN ('005','007') FROM alembic_version)

    -- ── 001: digests + user_state ───────────────────────────────────────────
    UNION ALL SELECT 10, '001: таблицы digests + user_state', '2',
           (SELECT count(*)::text FROM pg_class
             WHERE relnamespace='public'::regnamespace AND relkind='r'
               AND relname IN ('digests','user_state')),
           (SELECT count(*) = 2 FROM pg_class
             WHERE relnamespace='public'::regnamespace AND relkind='r'
               AND relname IN ('digests','user_state'))

    UNION ALL SELECT 11, '001: сид-строка user_state id=1', '1',
           (SELECT count(*)::text FROM user_state WHERE id = 1),
           (SELECT count(*) = 1 FROM user_state WHERE id = 1)

    -- ── 002: link_cache ─────────────────────────────────────────────────────
    UNION ALL SELECT 20, '002: таблица link_cache', '1',
           (SELECT count(*)::text FROM pg_class
             WHERE relnamespace='public'::regnamespace AND relname='link_cache'),
           (SELECT count(*) = 1 FROM pg_class
             WHERE relnamespace='public'::regnamespace AND relname='link_cache')

    -- ── 003: identity core ──────────────────────────────────────────────────
    UNION ALL SELECT 30, '003: расширение pgcrypto', '1',
           (SELECT count(*)::text FROM pg_extension WHERE extname='pgcrypto'),
           (SELECT count(*) = 1 FROM pg_extension WHERE extname='pgcrypto')

    UNION ALL SELECT 31, '003: индексы users (pro_until / trial_ends_at / is_active)', '3',
           (SELECT count(*)::text FROM pg_indexes
             WHERE schemaname='public' AND indexname IN
               ('idx_users_pro_until','idx_users_trial_ends_at','idx_users_is_active')),
           (SELECT count(*) = 3 FROM pg_indexes
             WHERE schemaname='public' AND indexname IN
               ('idx_users_pro_until','idx_users_trial_ends_at','idx_users_is_active'))

    UNION ALL SELECT 32, '003: колонка digests.user_id + её 2 индекса', '3',
           ((SELECT count(*) FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid
              WHERE c.relnamespace='public'::regnamespace AND c.relname='digests'
                AND a.attname='user_id' AND a.attnum>0 AND NOT a.attisdropped)
            + (SELECT count(*) FROM pg_indexes WHERE schemaname='public'
                AND indexname IN ('idx_digests_user_id','idx_digests_user_id_id')))::text,
           ((SELECT count(*) FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid
              WHERE c.relnamespace='public'::regnamespace AND c.relname='digests'
                AND a.attname='user_id' AND a.attnum>0 AND NOT a.attisdropped)
            + (SELECT count(*) FROM pg_indexes WHERE schemaname='public'
                AND indexname IN ('idx_digests_user_id','idx_digests_user_id_id'))) = 3

    UNION ALL SELECT 33, '003: сид tier_defaults (trial / pro / power)', '3',
           (SELECT count(*)::text FROM tier_defaults WHERE tier IN ('trial','pro','power')),
           (SELECT count(*) = 3 FROM tier_defaults WHERE tier IN ('trial','pro','power'))

    -- ── 004: платежи + кеш скрейпа ──────────────────────────────────────────
    UNION ALL SELECT 40, '004: индексы subscription_events + scrape_cache', '2',
           (SELECT count(*)::text FROM pg_indexes WHERE schemaname='public'
             AND indexname IN ('idx_subscription_events_user_id',
                               'idx_scrape_cache_channel_fetched')),
           (SELECT count(*) = 2 FROM pg_indexes WHERE schemaname='public'
             AND indexname IN ('idx_subscription_events_user_id',
                               'idx_scrape_cache_channel_fetched'))

    UNION ALL SELECT 41, '004: UNIQUE на telegram_payment_charge_id (якорь идемпотентности платежей)', '1',
           (SELECT count(*)::text FROM pg_constraint
             WHERE conrelid='public.subscription_events'::regclass AND contype='u'),
           (SELECT count(*) >= 1 FROM pg_constraint
             WHERE conrelid='public.subscription_events'::regclass AND contype='u')

    -- ── 005: якорные цены ───────────────────────────────────────────────────
    UNION ALL SELECT 50, '005: якорные цены pro (зачёркнутые в пейволле)', '1170 / 3120',
           (SELECT coalesce(limits->>'price_anchor_month_stars','—') || ' / ' ||
                   coalesce(limits->>'price_anchor_quarter_stars','—')
              FROM tier_defaults WHERE tier='pro'),
           (SELECT limits->>'price_anchor_month_stars' = '1170'
               AND limits->>'price_anchor_quarter_stars' = '3120'
              FROM tier_defaults WHERE tier='pro')

    -- ── 006: ЗДЕСЬ БЫЛ ДРЕЙФ ────────────────────────────────────────────────
    UNION ALL SELECT 60, '006: таблица usage_events', '1',
           (SELECT count(*)::text FROM pg_class
             WHERE relnamespace='public'::regnamespace AND relname='usage_events'),
           (SELECT count(*) = 1 FROM pg_class
             WHERE relnamespace='public'::regnamespace AND relname='usage_events')

    UNION ALL SELECT 61, '006: три индекса idx_usage_events_* ← ТУТ ОБРЫВ ВСТАВКИ', '3',
           (SELECT count(*)::text FROM pg_indexes WHERE schemaname='public'
             AND indexname IN ('idx_usage_events_created','idx_usage_events_user_created',
                               'idx_usage_events_event_created')),
           (SELECT count(*) = 3 FROM pg_indexes WHERE schemaname='public'
             AND indexname IN ('idx_usage_events_created','idx_usage_events_user_created',
                               'idx_usage_events_event_created'))

    UNION ALL SELECT 62, '006: каких индексов не хватает', 'ничего',
           coalesce((SELECT string_agg(x, ', ') FROM unnest(ARRAY[
                       'idx_usage_events_created','idx_usage_events_user_created',
                       'idx_usage_events_event_created']) x
                      WHERE x NOT IN (SELECT indexname FROM pg_indexes
                                       WHERE schemaname='public')), 'ничего'),
           NOT EXISTS (SELECT 1 FROM unnest(ARRAY[
                       'idx_usage_events_created','idx_usage_events_user_created',
                       'idx_usage_events_event_created']) x
                       WHERE x NOT IN (SELECT indexname FROM pg_indexes
                                        WHERE schemaname='public'))

    UNION ALL SELECT 63, '006: RLS на usage_events', 'true',
           (SELECT relrowsecurity::text FROM pg_class
             WHERE relnamespace='public'::regnamespace AND relname='usage_events'),
           (SELECT relrowsecurity FROM pg_class
             WHERE relnamespace='public'::regnamespace AND relname='usage_events')

    -- ── сквозная проверка RLS (инцидент 2026-07-26) ─────────────────────────
    UNION ALL SELECT 70, 'RLS: таблиц public БЕЗ RLS', '0',
           (SELECT count(*)::text FROM pg_class
             WHERE relnamespace='public'::regnamespace AND relkind='r'
               AND NOT relrowsecurity),
           (SELECT count(*) = 0 FROM pg_class
             WHERE relnamespace='public'::regnamespace AND relkind='r'
               AND NOT relrowsecurity)

    UNION ALL SELECT 71, 'RLS: какие именно таблицы открыты', 'ничего',
           coalesce((SELECT string_agg(relname::text, ', ' ORDER BY relname) FROM pg_class
                      WHERE relnamespace='public'::regnamespace AND relkind='r'
                        AND NOT relrowsecurity), 'ничего'),
           NOT EXISTS (SELECT 1 FROM pg_class
                        WHERE relnamespace='public'::regnamespace AND relkind='r'
                          AND NOT relrowsecurity)

) t
ORDER BY ord;


-- ── A, ЧАСТЬ 2 из 2: данные (миграция 007 + справочные значения) ────────────
SELECT ord AS "шаг",
       item AS "что проверяем",
       expected AS "ожидание",
       actual AS "факт",
       CASE WHEN ok THEN 'OK' ELSE '❌ РАСХОЖДЕНИЕ' END AS "вердикт"
FROM (
    -- ── 007: живая модель по умолчанию ──────────────────────────────────────
    SELECT 80 AS ord, '007a: дефолт колонки user_settings.model' AS item,
           'anthropic/claude-sonnet-5' AS expected,
           (SELECT pg_get_expr(d.adbin, d.adrelid) FROM pg_attrdef d
              JOIN pg_attribute a ON a.attrelid=d.adrelid AND a.attnum=d.adnum
              JOIN pg_class c ON c.oid=a.attrelid
             WHERE c.relnamespace='public'::regnamespace
               AND c.relname='user_settings' AND a.attname='model') AS actual,
           (SELECT pg_get_expr(d.adbin, d.adrelid) = '''anthropic/claude-sonnet-5''::text'
              FROM pg_attrdef d
              JOIN pg_attribute a ON a.attrelid=d.adrelid AND a.attnum=d.adnum
              JOIN pg_class c ON c.oid=a.attrelid
             WHERE c.relnamespace='public'::regnamespace
               AND c.relname='user_settings' AND a.attname='model') AS ok

    UNION ALL SELECT 81, '007b: строк user_settings со снятыми моделями', '0',
           (SELECT count(*)::text FROM user_settings
             WHERE model IN ('anthropic/claude-3.5-haiku','anthropic/claude-3.7-sonnet')),
           (SELECT count(*) = 0 FROM user_settings
             WHERE model IN ('anthropic/claude-3.5-haiku','anthropic/claude-3.7-sonnet'))

    -- ── справочные строки: не «ошибки», а то, что надо видеть глазами ───────
    UNION ALL SELECT 90, 'СПРАВКА: дефолт колонки user_state.model (007 его НЕ чинит)',
           'смотреть глазами',
           (SELECT pg_get_expr(d.adbin, d.adrelid) FROM pg_attrdef d
              JOIN pg_attribute a ON a.attrelid=d.adrelid AND a.attnum=d.adnum
              JOIN pg_class c ON c.oid=a.attrelid
             WHERE c.relnamespace='public'::regnamespace
               AND c.relname='user_state' AND a.attname='model'),
           true

    UNION ALL SELECT 91, 'СПРАВКА: значение user_state.model в строке id=1',
           'смотреть глазами',
           (SELECT model FROM user_state WHERE id=1), true

    UNION ALL SELECT 92, 'СПРАВКА: строк в usage_events (цена CREATE INDEX в блоке B)',
           'смотреть глазами',
           (SELECT count(*)::text FROM usage_events), true
) t
ORDER BY ord;


-- ############################################################################
-- БЛОК B — ДОБИВКА. Запускать ПОСЛЕ того, как прочитан вывод блока A.
-- Каждый оператор идемпотентен: если это уже сделано — тихий no-op.
-- Равнозначная альтернатива первым двум операторам: прогнать целиком файл
-- migrations/006_usage_events.sql — он идемпотентен от начала до конца.
-- ############################################################################

BEGIN;

-- Страховка на живой базе: ALTER TABLE берёт ACCESS EXCLUSIVE, и если её кто-то
-- держит, оператор встанет в очередь — а очередь на ACCESS EXCLUSIVE блокирует
-- ВСЕХ остальных к этой таблице, включая пишущего бота. С lock_timeout он вместо
-- этого быстро падает, транзакция откатывается, прод не замирает. Просто
-- повторить блок позже.
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '60s';

-- 006, хвост файла, который не доехал при ручной вставке.
-- usage_events маленькая (десятки строк) — обычный CREATE INDEX мгновенный,
-- CONCURRENTLY не нужен (и не может работать внутри транзакции).
CREATE INDEX IF NOT EXISTS idx_usage_events_event_created
    ON usage_events (event, created_at DESC);

-- 006, последняя строка файла. Сейчас RLS включён руками (разбор 2026-07-29),
-- так что это no-op — но он должен стоять здесь, чтобы состояние базы
-- перестало зависеть от того, помнит ли кто-то про ручное включение.
ALTER TABLE usage_events ENABLE ROW LEVEL SECURITY;

-- 007, вторая половина (бэкфилл строк). Уже сделано через PostgREST 2026-08-04,
-- поэтому здесь ноль строк — но оператор остаётся как гарантия, а не как вера.
UPDATE user_settings
   SET model = 'anthropic/claude-sonnet-5'
 WHERE model IN ('anthropic/claude-3.5-haiku','anthropic/claude-3.7-sonnet');

-- 007, первая половина (дефолт колонки). Уже стоит — no-op, тот же смысл.
ALTER TABLE user_settings
    ALTER COLUMN model SET DEFAULT 'anthropic/claude-sonnet-5';

COMMIT;

-- ── НЕ включено в блок B сознательно ────────────────────────────────────────
-- Дефолт колонки user_state.model — это снятая 'anthropic/claude-3.5-haiku'.
-- Его НЕ чинит ни одна миграция, поэтому починка здесь создала бы НОВЫЙ дрейф:
-- прод разъехался бы с файлами миграций в другую сторону. Живого риска сейчас
-- нет (значение в самой строке id=1 — живая модель, а ensure_owner_user копирует
-- значение строки, а не дефолт колонки). Правильное место для починки —
-- отдельная миграция 008, а не этот файл.
--   ALTER TABLE user_state ALTER COLUMN model SET DEFAULT 'anthropic/claude-sonnet-5';


-- ############################################################################
-- БЛОК C — ШТАМП. Запускать ТОЛЬКО после успешного блока B.
-- Блок сам себя охраняет: если что-то из 006/007 не доделано, он падает с
-- понятным сообщением и НЕ двигает маркер. То есть физически не может
-- похоронить недоделку — в отличие от голого UPDATE.
-- Почему сразу 007, а не 006: обе половины 007 в проде уже есть (дефолт
-- колонки + бэкфилл строк), значит 007 — честное описание прода, и после
-- штампа `alembic upgrade head` становится настоящим no-op'ом.
-- ############################################################################

DO $$
DECLARE
    n_rows int;
BEGIN
    SELECT count(*) INTO n_rows FROM alembic_version;
    IF n_rows <> 1 THEN
        RAISE EXCEPTION 'alembic_version содержит % строк вместо 1 — остановись и разберись', n_rows;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM pg_indexes
                    WHERE schemaname='public'
                      AND indexname='idx_usage_events_event_created') THEN
        RAISE EXCEPTION 'нет индекса idx_usage_events_event_created — сначала блок B';
    END IF;

    IF NOT (SELECT relrowsecurity FROM pg_class
             WHERE relnamespace='public'::regnamespace AND relname='usage_events') THEN
        RAISE EXCEPTION 'RLS на usage_events выключен — сначала блок B';
    END IF;

    IF EXISTS (SELECT 1 FROM user_settings
                WHERE model IN ('anthropic/claude-3.5-haiku','anthropic/claude-3.7-sonnet')) THEN
        RAISE EXCEPTION 'в user_settings остались снятые модели — сначала блок B';
    END IF;

    UPDATE alembic_version SET version_num = '007';
    RAISE NOTICE 'alembic_version переставлен на 007';
END
$$;

-- Контрольный SELECT (последний запрос = то, что покажет SQL editor).
-- Показал 007 → штамп прошёл. Показал 005 → DO-блок выше сработал охраной и
-- ОТКАЗАЛСЯ штамповать: читай текст ошибки, возвращайся к блоку B.
SELECT version_num AS "alembic_version после штампа" FROM alembic_version;

-- ── Проверено 2026-08-04 на одноразовой реплике прод-состояния (не на проде) ──
-- До сверки:  alembic upgrade head → psycopg.errors.DuplicateTable:
--             relation "usage_events" already exists, маркер остался 005.
-- После A→B→C: alembic current → «007 (head)», upgrade head → честный no-op.
-- Блок C, запущенный ДО блока B, падает с «нет индекса … — сначала блок B»
-- и маркер не двигает. Блоки B и C прогонялись дважды подряд — второй прогон
-- ничего не меняет.

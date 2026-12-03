"""filter_ads must survive the malformed answers seen in prod and still drop ads.

Prod 2026-11: the model echoed the JSON schema from the prompt back instead of
answering, AdBatchResult validation failed, and the whole batch was kept
(fail-open) — ads leaked into the digest.
"""
import asyncio
import json

from digest_bot.ai import filter_ads


class _Msg:
    def __init__(self, content):
        self.content = content


class _Choice:
    def __init__(self, content):
        self.message = _Msg(content)


class _Usage:
    prompt_tokens = 10
    completion_tokens = 5
    total_tokens = 15


class _Resp:
    def __init__(self, content):
        self.choices = [_Choice(content)]
        self.usage = _Usage()


class _Completions:
    def __init__(self, content):
        self._content = content
        self.calls = []

    async def create(self, **kwargs):
        self.calls.append(kwargs)
        return _Resp(self._content)


class _Chat:
    def __init__(self, content):
        self.completions = _Completions(content)


class FakeClient:
    def __init__(self, content):
        self.chat = _Chat(content)


POSTS = [
    {"channel": "a", "text": "Разбор архитектуры с фактами"},
    {"channel": "b", "text": "Купи курс, скидка 50%, успей до пятницы!"},
]


def _run(content):
    client = FakeClient(content)
    kept = asyncio.run(filter_ads(POSTS, client=client, model="cheap/model"))
    return kept, client.chat.completions.calls


def test_valid_answer_drops_the_ad():
    kept, _ = _run(json.dumps({"posts": [{"index": 0, "is_ad": False}, {"index": 1, "is_ad": True}]}))
    assert [p["channel"] for p in kept] == ["a"]


def test_fenced_answer_is_parsed():
    body = json.dumps({"posts": [{"index": 0, "is_ad": False}, {"index": 1, "is_ad": True}]})
    kept, _ = _run(f"```json\n{body}\n```")
    assert [p["channel"] for p in kept] == ["a"]


def test_schema_echo_fails_open_without_raising():
    echo = json.dumps({"$defs": {"PostAdLabel": {}}, "properties": {}, "title": "AdBatchResult", "type": "object"})
    kept, _ = _run(echo)
    assert len(kept) == 2


def test_empty_answer_fails_open_without_raising():
    kept, _ = _run("")
    assert len(kept) == 2


def test_prompt_has_example_not_schema_dump():
    _, calls = _run(json.dumps({"posts": []}))
    system = calls[0]["messages"][0]["content"]
    assert "$defs" not in system and "properties" not in system
    assert '"is_ad": true' in system
    assert "response_format" not in calls[0]
    assert calls[0]["max_tokens"] > 0

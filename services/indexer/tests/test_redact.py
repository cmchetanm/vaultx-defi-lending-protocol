import requests
from vaultx_indexer.redact import describe, redact_urls

KEY = "fake-test-key-fake-test-key-0000"  # not a secret: the value the redaction must remove


def test_http_error_from_a_keyed_rpc_url_keeps_only_the_host():
    exc = requests.HTTPError(
        f"400 Client Error: Bad Request for url: https://eth-sepolia.g.alchemy.com/v2/{KEY}"
    )
    out = describe(exc)
    assert KEY not in out
    assert (
        out == "400 Client Error: Bad Request for url: https://eth-sepolia.g.alchemy.com/<redacted>"
    )


def test_keys_in_query_string_and_user_info_are_removed():
    for url in (
        f"https://rpc.example/?apikey={KEY}",
        f"https://user:{KEY}@rpc.example/path",
        f"wss://rpc.example/ws/{KEY}",
    ):
        out = redact_urls(f"failed: {url} (timeout)")
        assert KEY not in out
        assert "rpc.example/<redacted> (timeout)" in out


def test_text_without_urls_is_unchanged_and_truncated():
    assert redact_urls("chain id 31337 != 11155111") == "chain id 31337 != 11155111"
    assert len(describe(ValueError("x" * 900))) == 500

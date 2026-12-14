"""Keep RPC credentials out of logs and the jobs table.

Hosted RPC endpoints carry their API key in the URL path, query or user-info, and HTTP errors
quote the full URL (requests: "400 Client Error: Bad Request for url: https://host/v2/<key>").
Only the scheme and host of a URL survive here.
"""

import re

_URL = re.compile(
    r"""(?P<scheme>[a-zA-Z][a-zA-Z0-9+.-]*)://(?:[^@/\s'"]*@)?(?P<host>[^/\s'"?#@]+)[^\s'"]*"""
)


def redact_urls(text: str) -> str:
    return _URL.sub(lambda m: f"{m['scheme']}://{m['host']}/<redacted>", text)


def describe(exc: BaseException, limit: int = 500) -> str:
    """`str(exc)` with URLs reduced to their host, then truncated."""
    return redact_urls(str(exc))[:limit]

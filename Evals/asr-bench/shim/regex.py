"""Stand-in for the third-party `regex` package (add-asr-benchmarks design.md D6).

The vendored Open ASR Leaderboard normalizer imports `regex` at module level, but its English
path (`EnglishTextNormalizer`) never calls it. `bench.py` puts this folder first on `sys.path`
so the normalizer runs unmodified on the system Python; any call into the multilingual path
fails loudly instead of returning text.
"""

U = 0

_MESSAGE = "the English normalizer never calls regex; the multilingual path is not supported"


def findall(*args, **kwargs):
    raise RuntimeError(_MESSAGE)


def sub(*args, **kwargs):
    raise RuntimeError(_MESSAGE)

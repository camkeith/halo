// This file links MLX and its Metal library into HaloLLM.xpc and nowhere else, together with the language
// model modules (mlx-swift-lm, swift-transformers' Tokenizers and swift-jinja) that add-llm-service builds on.
import Jinja
import MLX
import MLXLLM
import MLXLMCommon
import Tokenizers

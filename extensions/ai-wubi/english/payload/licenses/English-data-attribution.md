| 语言模型语料 | LCCC（清华 `thu-coai/lccc`，微博对话） | MIT | 口语对话，补维基缺的日常用语；两份语料合并统计。`tools/corpus/parquet_to_text.py` 转文本，`dict-convert bigram` 统计 |
| 英文词频 | wordfreq（Python 包） | 代码 MIT，数据 CC-BY-SA 等 | 只取每个词的 Zipf 频率数字给英文补全排序，`tools/corpus/english_frequency.py` 生成 `english-frequency.tsv`（gitignore） |
| 英文语言模型语料 | [FineWeb](https://huggingface.co/datasets/HuggingFaceFW/fineweb)（Hugging Face，sample-10BT 的一部分，写作类） | ODC-By 1.0，须署名；同时受 Common Crawl 使用条款约束 | `tools/corpus/english_corpus.py` 按写死的 revision 下载、去重、按文档切成训练 / 调参 / 测试 / 验收四份（`data/`，gitignore）。原始语料与切出的文本不进仓库、不随包，随包的只有从训练那份统计出的 `lm-en.qj`（META 写全五个来源的署名）；评测集只在本机用 |
| 英文语言模型语料 | [SODA](https://huggingface.co/datasets/allenai/soda)（Allen Institute for AI，Kim et al. 2023，合成的日常对话，聊天类） | CC BY 4.0，须署名 | 同上 |
| 英文语言模型语料 | [WildChat-1M](https://huggingface.co/datasets/allenai/WildChat-1M)（Allen Institute for AI，Zhao et al. 2024，只取用户说的话，聊天类） | ODC-By 1.0，须署名 | 同上 |
| 英文语言模型语料 | [Ubuntu IRC](https://huggingface.co/datasets/common-pile/ubuntu_irc_filtered)（irclogs.ubuntu.com，Common Pile 整理，技术类） | 公共领域，无署名要求，仍注明出处 | 同上 |
| 英文语言模型语料 | [OpenAssistant oasst2](https://huggingface.co/datasets/OpenAssistant/oasst2)（OpenAssistant / LAION，只取用户说的话，聊天类） | Apache-2.0，保留版权与许可声明 | 同上 |
| 英文语言模型（产品） | 上面五份语料的训练那份统计（`dict-convert english-ngram`，二元 29 万 / 三元 35 万，9.8 MB） | `ODC-By-1.0 AND CC-BY-4.0 AND Apache-2.0`（写在 `lm-en.qj` 的 META） | 英文候选按上文排序；与误拼表一起等 `data-v9` 发出后随包，没有它时英文候选按词频排 |

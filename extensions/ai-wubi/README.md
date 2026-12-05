# Nova AI 五笔（macOS 实验方案）

以极点五笔 86 编码连续组句。分号指定短码边界，空格或标点提交。Tab 定位词块，数字选词。F4 可切换词频与本地 GPT-2 排序。大写英文缩写可直接混输，小写英文用反引号包围。

## 构建与测试

已在已安装 Nova 1.0.4 的 Apple Silicon Mac 上测试。当前原生打分模块使用 Nova 的 M4 CPU 后端，其他芯片尚需适配。需要 Xcode Command Line Tools、Python 3 和已安装到系统输入法目录的 Nova。该扩展是可选方案。

首次构建会下载固定版本的公开字典，并校验 SHA-256。日常输入在本机运行。

在本目录执行：

```sh
./build.sh
./tests/run.sh
bash installer/enable.sh "$PWD"
```

在 Nova 菜单中重新部署，按 F4 选择「Nova AI 五笔」。输入 `q;shsvny;gkqklwtynyghp;wdm;ytd,ltif;s;thtcwhnt.`，预期得到「我想要以整句输入以下这段话，输入法要怎么修改。」。单独输入 `udng` 可在「关怀」和「翔」之间选择。

程序读取 Nova 应用自带的 GPT-2 模型。构建时从本仓库的 `nova-schema/nova_lexicon.txt` 生成词频与字对统计。局部选词记录仅写入用户的 Nova 数据目录。空码修复为实验功能。

字典及拼音反查配置取自 [KyleBing/rime-wubi86-jidian](https://github.com/KyleBing/rime-wubi86-jidian/tree/84a20e47ea0f5844090a36713526dc927a6b6b82)，附该版本的 LICENSE-dictionary。用户词库模板为空。

## 完整定制版源码

此目录保留面向 Nova 1.0.4 的独立实现。主线的五笔 86 插件仍通过原来的入口工作。下列可选模块以 Apple Silicon 为目标。

- 五笔引擎 0.3.6.8 包含短码断码、码表分段、整句与单字候选，以及日期、星期和时间快捷输入。用户词库由空模板起步。
- `frontend/` 为该版本的 Swift 输入法前端及 C++ 候选面板。运行 `bash frontend/build.sh` 生成 `frontend/build/Squirrel`，供基于 1.0.4 的应用包使用。设置提供全拼和五笔整句；Shift 切换英文；选中候选使用蓝底白字。标点定位 1.5 一次提交两个符号，通过已获辅助功能授权的 Nova 进程异步投递方向键。菜单分别显示授权和投递状态。目标编辑器是否响应需实机检查。
- `english/` 包含 Glimmer 英文适配 0.2.0。在本扩展目录将 https://github.com/OpenFabrica/glimmer 克隆到 `glimmer-study` 并检出 `c713cd85805db53fb587737ef534682d76b9b97f`。运行 `bash english/build.sh` 构建 Lua 原生桥。将该版 Glimmer 的 english.tsv、english-misspellings.tsv、lm-en.qj 放到 `english/payload/lua/nova_glimmer_data/`，在该数据目录执行 `shasum -a 256 -c ../../../data.sha256` 校验；上游生成说明见其 docs/notes/crate-notes.md。运行 `ruby english/payload/activate.rb enable` 启用。日常使用无需运行微明输入法。
- `quick-word/` 包含「选中文字造词」1.0.1 的 macOS Services 服务、设置程序与 UTF-8 词库写入脚本。运行 `bash quick-word/build.sh` 生成独立安装包。

前端基于 1.0.4，尚未将其设置窗口移植至当前主线的插件设置界面。原生前端、英文桥和模型需要另行构建或准备。

### 当前验证记录

在同一台 Mac 的隔离 Rime 数据目录内，`wq;tfq;yaya` 和 `dqpgvbrg;gmf;rhrh` 分别上屏「你先试试」和「确定好后再看看」，`date` 返回当天日期。旧测试例句中的「我想要以整句」目前可能首选「我想要心整句」；因此上文例句是期望值，旧版整套回归尚未通过。实际辅助功能授权和目标编辑器接收方向键需在登录会话中验证。

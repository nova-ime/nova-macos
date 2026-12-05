"""Compare boundaries and reranking on the same unmarked keystrokes."""
import os
import subprocess
import sys

cases = [
    ("nnxcrjuq", "已经提交"), ("ymyfyypv", "设计方案"),
    ("fdsvfghidgpw", "需要进一步研究"), ("ltifsthtcwhnt", "输入法要怎么修改"),
    ("qshsvcgkqklwtynyghpwdmytd", "我想要以整句输入以下这段话"),
    ("ygeeyjflktj", "请及时回复"), ("qrhfgggh", "我看一下"),
    ("ygedqyw", "请确认"), ("ddfmymyf", "大坝设计"),
    ("ghmfrjuqrbtf", "下周提交报告"), ("ygegmfsypu", "请再核实"),
    ("pwhukjg", "这个问题"), ("wqrhrh", "你看看"),
]
for mode, flags in [
    ("fixed+AI", {"WUBI_FIXED":"1"}),
    ("auto", {"WUBI_NO_AI":"1"}),
    ("auto+AI", {}),
]:
    result = subprocess.run(sys.argv[1:] + [k+" " for k,_ in cases],
                            env={**os.environ, **flags}, capture_output=True, text=True, check=True)
    output = [line[7:] for line in result.stdout.splitlines() if line.startswith("COMMIT ")]
    assert len(output) == len(cases)
    misses = [(wanted, got) for (_, wanted), got in zip(cases, output) if got != wanted]
    print(mode, len(cases)-len(misses), "/", len(cases), result.stdout.splitlines()[-1], misses, flush=True)

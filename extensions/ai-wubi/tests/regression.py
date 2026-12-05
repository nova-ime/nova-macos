"""Run in a private Rime user directory populated by tests/run.sh."""
import os
import pathlib
import re
import subprocess
import sys

exe, shared, data = sys.argv[1:]
def run(strings, ai=True, tree=False):
    env = os.environ.copy()
    if tree: env["WUBI_TREE"]="1"
    if not ai:
        env["WUBI_NO_AI"] = "1"
    result = subprocess.run([exe, shared, data, *strings], env=env,
                            check=True, text=True, capture_output=True)
    return result.stdout.splitlines()

example = "q;shsvny;gkqklwtynyghp;wdm;ytd,ltif;s;thtcwhnt."
checks = run([example, "ddfmymyfrbtfnnxcrjuqpjsj ", "q;p;^2shsv ", "ltif", "lwty;ltxif;"])
commits = [s[7:] for s in checks if s.startswith("COMMIT ")]
assert commits == ["我想要以整句输入以下这段话，", "输入法要怎么修改。", "大坝设计报告已经提交审查", "我之想要"], checks
assert "CAND 输入法 " in checks, checks
assert any("输入输入法" in s for s in checks if s.startswith("CAND")), checks
assert "p\t之" in pathlib.Path(data, "nova_wubi_choices.tsv").read_text().splitlines()
off = run(["q;shsvny;"], ai=False)
assert "MODEL 0" in off, off
on = run(["q;shsvny;"])
assert "MODEL 1" in on and any(s.startswith("CAND 我想要以 ") for s in on), on

mixed = [
    ("RCCddfm ", "RCC大坝"),
    ("ddfmRCCymyf ", "大坝RCC设计"),
    ("KKBpjsj.", "KKB审查。"),
    ("rbtfV2rjuq ", "报告V2提交"),
    ("RCC2<3ddfm ", "RCC3大坝"),
    ("RCC` Batoq Kelo`ddfm ", "RCC Batoq Kelo大坝"),
    ("q;RCC^1shsv ", "我RCC想要"),
    ("ddfm`RCC`ymyf ", "大坝RCC设计"),
    ("`Batoq Kelo`ddfm ", "Batoq Kelo大坝"),
    ("ymyf`Rev. 2-A/3; OK`.", "设计Rev. 2-A/3; OK。"),
    ("`RCC`ddfm` v1.2` ", "RCC大坝 v1.2"),
    ("q;`reporX<t` ", "我report"),
    ("q;`RCC`^1shsv ", "我RCC想要"),
]
for mode in (False, True):
    for keys,expected in mixed:
        lines=run([keys],mode)
        commits=[s[7:] for s in lines if s.startswith("COMMIT ")]
        assert commits==[expected],(keys,expected,lines)
print("Mixed-input regression checks passed.")

def tree_rows(keys):
    lines=run([keys],tree=True)
    return [row.split("\t") for row in lines[lines.index("TREE_BEGIN")+1:lines.index("TREE_END")] if row]

for code,expected in [("udng",{"关怀","翔"}),("whtf",{"修行","候选","修造","鞗"})]:
    lines=run([code],tree=True)
    items=next(line for line in lines if line.startswith("CAND ")).split()[1:]
    assert set(items)==expected and not tree_rows(code),(code,lines)
    for number,word in enumerate(items,1):
        assert "COMMIT "+word in run([code+str(number)]),(code,number,word)
    print(code," ".join(f"{i} {w}" for i,w in enumerate(items,1)))

example_tree="trwujegdfcu;wclfaehi"
rows=tree_rows(example_tree)
assert [r[4].split("\x1f")[0] for r in rows]==["我们","明天","去","公园","散步"],rows
assert ["c" in r[0] for r in rows]==[False,True,False,True,False],rows
assert [(int(r[1]),int(r[2])) for r in rows]==[(0,4),(4,8),(8,12),(12,16),(16,20)],rows
rows=tree_rows(example_tree+"^")
assert "f" in rows[-1][0] and rows[-1][5].split("\x1f")[2:]==["20","16"],rows
rows=tree_rows("q;p;^2")
assert rows[-1][0].startswith("1"),rows
rows=tree_rows("ddfmRCCymyf")
assert [r[3] for r in rows]==["ddfm","RCC","ymyf"],rows
assert not tree_rows(example_tree+" ")
print("Native tree checks passed.")

# Generate deterministic codes directly from the installed 86 table.
lookup = {}
for row in pathlib.Path(data, "wubi86_jidian.dict.yaml").read_text().splitlines():
    fields = row.split("\t")
    if len(fields)>=2 and re.fullmatch("[a-y]{1,4}",fields[1]):
        lookup.setdefault(fields[0],set()).add(fields[1])
samples = [
    "大坝 设计 报告 已经 提交 审查", "输入法 要 怎么 修改", "施工 计划 已经 完成",
    "设计 方案 需要 调整", "项目 进度 正常", "工程 质量 管理", "大坝 安全 监测",
    "水库 水位 上升", "设计 单位 提交 报告", "合同 管理 工作", "技术 人员 参加 会议",
    "水电 工程 设计", "工程 项目 管理", "需要 进一步 研究", "我们 明天 开会",
    "今天 下午 有 时间", "这个 问题 怎么 解决", "请 及时 回复", "我 想要 修改",
    "以下 是 工作 计划", "已经 完成 初步 设计", "根据 实际 情况 调整",
    "会议 时间 已经 确定", "报告 已经 收到", "施工 单位 需要 配合",
]
typed, expected = [],[]
for sample in samples:
    words=sample.split()
    assert all(w in lookup for w in words), [w for w in words if w not in lookup]
    codes=[min(lookup[w], key=lambda s:(len(s),s)) for w in words]
    typed.append("".join(c+(";" if len(c)<4 else "") for c in codes)+" ")
    expected.append("".join(words))
for mode in (False, True):
    lines=run(typed,mode)
    actual=[s[7:] for s in lines if s.startswith("COMMIT ")]
    assert len(actual)==len(expected),lines
    print("AI",mode,"top1",sum(a==b for a,b in zip(actual,expected)),"/",len(expected),lines[-1])
    for a,b in zip(actual,expected):
        if a!=b: print("miss",b,"=>",a)
print("Regression checks passed.")

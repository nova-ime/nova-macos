// Shared-engine regressions. Run after the standard cases to avoid seeding their history.
{
  // The annotation replay can leave another layout directory pinned in this session.
  api->set_property(sid, "nova_layout_dir", "");
  auto has = [&](const char* name, const std::string& text) {
    expect_eq(name, r.get_tree().find(text) != std::string::npos ? "1" : "0", "1");
  };
  auto key = [&](int k) { api->process_key(sid, k, 0); };
  auto select_text = [&](const char* name, const std::string& text) {
    const auto tree = r.get_tree();
    const auto at = tree.find("\t" + text + "\x1f");
    if (at == std::string::npos) { expect_eq(name, "missing", text); return; }
    int number = -4;
    for (size_t i = 0; i <= at; ++i) number += tree[i] == '\t';
    if (number < 1 || number > 9) { expect_eq(name, "invalid index", text); return; }
    key('0' + number);
  };
  for (auto seq : {"db", "vidb", "zidb"}) {
    r.setup("flypy", "");
    api->set_property(sid, "nova_fuzzy", "in-ing,z-zh");
    r.commit_keys(seq);
    has(seq, std::string(seq) == "db" ? "定" : "指定");
  }
  for (bool prior : {false, true}) {
    r.setup("flypy", "");
    api->set_property(sid, "nova_fuzzy", "in-ing");
    if (prior) r.commit_keys("nihc ");
    r.commit_keys("qb");
    has(prior ? "qb_after_commit_column" : "qb_column", "o");
    key(0xff09);
    if (r.get_tree().find("青") == std::string::npos) key(0xff56);
    select_text("qb_find_qing", "青");
    RIME_STRUCT(RimeCommit, result);
    const bool ok = api->get_commit(sid, &result);
    expect_eq("qb_pick_qing", ok && result.text ? result.text : "", "青");
    if (ok) api->free_commit(&result);
  }
  api->set_property(sid, "nova_fuzzy", "");
  r.setup("zrm", "");
  r.commit_keys("uivgju");
  key(0xff09);
  has("suffix_range", "整句\x1f\x1f" "6\x1f" "2");
  select_text("suffix_pick", "整句");
  has("suffix_after_choice", "\t2\t6\tvgju\t整句");
  has("suffix_keep_prefix", "\t0\t2\tui\t市");
  for (auto seq : {"wz", "ui"}) {
    r.setup("zrm", "");
    r.commit_keys(seq);
    key(0xff09);
    const std::string target = std::string(seq) == "wz" ? "炜" : "屎";
    for (int i = 0; i < 90 && r.get_tree().find(target) == std::string::npos; ++i) key(0xff56);
    has(seq, target);
  }
  for (auto seq : {"banovafangdaozhongjian", "zhegenovahaoyong"}) {
    r.setup("quanpin", "");
    api->set_option(sid, "quanpin", True);
    api->set_option(sid, "english", True);
    r.commit_keys(seq);
    has(seq, "\tnova\x1f");
    has("mixed_preserve_prefix", seq[0] == 'b' ? "\t把\x1f" : "\t这个\x1f");
  }
}

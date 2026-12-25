// Replay the same unpacked market archive on both engines, without a user profile.
if (const char* plugin = getenv("NOVA_COMPONENT_DIR")) {
  for (std::string layout : {"quanpin", "zrm", "flypy", "mspy", "sogou"}) {
    auto type = [&](const char* hooks, std::string seq) {
      r.setup(layout, hooks);
      api->set_option(sid, "quanpin", layout == "quanpin");
      std::string dir = std::string(shared_dir) + "/plugins/" + layout + "/";
      api->set_property(sid, "nova_layout_dir", dir.c_str());
      return r.type_and_get_cand0(seq);
    };
    const std::string seq = layout == "quanpin" ? "huohuohuohuo" : "hohohoho";
    const auto original = type("", seq);
    expect_eq("component_first", type(plugin, seq), original);
    expect_eq("component_visible", r.get_tree().find("燚") != std::string::npos ? "yes":"no", "yes");
    api->process_key(sid, '1', 0);
    RIME_STRUCT(RimeCommit, cm);
    bool ok = api->get_commit(sid, &cm);
    expect_eq(("component_commit_" + layout).c_str(), ok && cm.text ? cm.text : "", "燚");
    if (ok) api->free_commit(&cm);
    type(plugin, seq + "H");
    expect_eq("component_aux", r.get_tree().find("燚") == std::string::npos ? "yes":"no", "yes");
    type("", seq);
    expect_eq("component_off", r.get_tree().find("燚") == std::string::npos ? "yes":"no", "yes");
  }
}

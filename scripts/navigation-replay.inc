// Optional replay of the same staged archives that the validators consume.
if (const char* plugin = getenv("NOVA_NAVIGATION_DIR")) {
  const char* annotation = getenv("NOVA_ANNOTATION_DIR");
  std::string both = plugin;
  if (annotation) both += std::string("\n") + annotation;
  auto prop = [&](const char* key) {
    char buf[16384] = {};
    api->get_property(sid, key, buf, sizeof(buf));
    return std::string(buf);
  };
  auto setup = [&](const std::string& layout, bool enabled) {
    r.setup(layout, enabled ? both : "");
    api->set_option(sid, "quanpin", layout == "quanpin");
    std::string dir = std::string(shared_dir) + "/plugins/" + layout + "/";
    api->set_property(sid, "nova_layout_dir", dir.c_str());
  };
  for (std::string layout : {"zrm", "quanpin", "flypy", "mspy", "sogou"}) {
    const std::string spelling = layout == "quanpin" ? "shihao" : "niha";
    const char* tag = layout.c_str();
    setup(layout, false);
    const auto first = r.type_and_get_cand0(spelling);
    const auto tree = r.get_tree();
    const std::string code = api->get_input(sid);
    setup(layout, true);
    expect_eq(tag, r.type_and_get_cand0(spelling), first);
    expect_eq("navigation_tree_before_jump", r.get_tree(), tree);
    expect_eq("navigation_ctrl_h", api->process_key(sid, 'h', 4) ? "moved" : "miss", "moved");
    expect_eq("navigation_input_preserved", api->get_input(sid), code);
    expect_eq("navigation_second_segment", prop("nova_cursor"), "2");
    expect_eq("navigation_focus", prop("nova_jump_before"), code + "|2");
    setup(layout, false);
    expect_eq("navigation_disabled", r.type_and_get_cand0(spelling), first);
    expect_eq("navigation_disabled_tree", r.get_tree(), tree);
    expect_eq("navigation_no_stale_focus", prop("nova_jump_before"), "");
  }
  setup("zrm", true);
  r.type_and_get_cand0("nini");
  for (const auto* position : {"0","2","0"}) {
    expect_eq("navigation_cycle_handled", api->process_key(sid, 'n', 4) ? "yes":"no", "yes");
    expect_eq("navigation_cycle", prop("nova_cursor"), position);
  }
  for (const auto* raw : {"niA", "ni`a", "gvAX", "gvdhMD"}) {
    setup("zrm", true);
    r.type_and_get_cand0(raw);
    expect_eq("navigation_protected_annotation", prop("nova_annotations"), "");
    api->process_key(sid, raw[0], 4);
    expect_eq("navigation_protected_focus", prop("nova_jump_before"), "");
  }
  setup("zrm", false);
}

// Optional live-dictionary gate. Run inside the isolated invariant test session.
if (const char* codes = getenv("NOVA_ANNOTATION_CODES")) {
  std::ifstream file(codes);
  std::map<std::string, std::string> table;
  std::string line;
  while (std::getline(file, line)) {
    auto tab = line.find('\t');
    if (tab != std::string::npos) table[line.substr(0, tab)] = line.substr(tab+1);
  }
  const char* path = getenv("NOVA_ANNOTATION_DIR");
  if (!path || !file.eof() || table.empty()) return 2;
  std::string plugin = path;
  auto prop = [&](const char* key) {
    char buf[16384] = {};
    api->get_property(sid, key, buf, sizeof(buf));
    return std::string(buf);
  };
  auto setup = [&](std::string layout, bool enabled) {
    r.setup(layout, enabled ? plugin : "");
    api->set_option(sid, "quanpin", layout == "quanpin");
    std::string dir = std::string(shared_dir) + "/plugins/" + layout + "/";
    api->set_property(sid, "nova_layout_dir", dir.c_str());
  };
  auto split = [](std::string s, char sep) {
    std::istringstream in(s);
    std::vector<std::string> parts;
    std::string part;
    while (std::getline(in, part, sep)) parts.push_back(part);
    return parts;
  };
  auto require = [&](bool ok, std::string name) {
    if (!ok) { ++failures; fprintf(stderr, "FAIL annotation %s\n", name.c_str()); }
  };
  for (std::string layout : {"zrm", "quanpin", "flypy", "mspy", "sogou"}) {
    int n = 0, recovered = 0;
    for (std::string code : {"ni","wo","ma","ta","li","de","ke","la","ba","da","zi","qi","bi","ji","gu","mi","du","ku","tu","mo"}) {
      setup(layout, false);
      auto top = r.type_and_get_cand0(code), tree = r.get_tree();
      require(prop("nova_annotations").empty(), "stale");
      setup(layout, true);
      require(top == r.type_and_get_cand0(code) && tree == r.get_tree(), layout + " parity " + code);
      auto rows = split(tree, '\n');
      for (auto note : split(prop("nova_annotations"), '\n')) {
        auto f = split(note, ':');
        auto col = split(rows.at(std::stoi(f.at(0))-1), '\t');
        auto text = split(col.at(std::stoi(f.at(1))+4), 31).at(0);
        std::string label = f.at(4);
        require(!label.empty() && table[text].substr(0,label.size()) == label, layout+" "+code+" "+text+" "+label+" vs "+table[text]);
        if (label.size() == 1 && label[0] >= 'a' && label[0] <= 'z') {
          setup(layout, true);
          auto filtered = r.type_and_get_cand0(code + char(label[0]-32));
          if (filtered == text || r.get_tree().find(text) != std::string::npos) ++recovered;
          require(prop("nova_annotations").empty(), "aux suppression " + layout + code);
        }
        ++n;
      }
    }
    require(recovered == n, layout+" auxiliary replay");
    require(n >= 20, layout+" coverage");
    printf("MATRIX %s %d %d\n", layout.c_str(), n, recovered);
  }
  if (getenv("NOVA_ANNOTATION_BENCH")) {
    std::vector<double> samples[2];
    auto rss = []() {
#ifdef __APPLE__
      mach_task_basic_info_data_t info = {};
      mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
      if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info, &count) == KERN_SUCCESS)
        return double(info.resident_size) / 1048576.;
#endif
      return 0.;
    };
    double initial = rss();
    for (int i=0; i<10; ++i) for (int j=0; j<2; ++j) {
      int mode = (i+j)%2;
      setup("zrm",mode);
      r.type_and_get_cand0("ni");
      for (int repeat=0; repeat<40; ++repeat) {
        api->clear_composition(sid);
        for (char c : std::string("nihk")) {
          auto begin = std::chrono::steady_clock::now();
          r.type_and_get_cand0(std::string(1,c));
          double us = std::chrono::duration<double,std::micro>(std::chrono::steady_clock::now()-begin).count();
          samples[mode].push_back(us);
        }
      }
    }
    printf("RSS %.2f %.2f\n", initial, rss());
    for (auto& v : samples) std::sort(v.begin(),v.end());
    for (int p : {50,95,99}) printf("LATENCY %d %.1f %.1f\n",p,samples[0][p*16],samples[1][p*16]);
  }
  api->destroy_session(sid);
  api->finalize();
  return failures ? 1 : 0;
}

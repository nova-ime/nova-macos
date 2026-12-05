require "yaml"
require "fileutils"
require "tempfile"
require "tmpdir"

source = File.dirname(File.realpath(__FILE__))
mode, directory = ARGV
abort "Expected enable or disable" unless %w[enable disable].include?(mode)
directory ||= File.join(Dir.home, "Library", "NovaSquirrel")
base = "/Library/Input Methods/NovaSquirrel.app/Contents"
schema = File.join(directory, "nova_ai_wubi.schema.yaml")
abort "Install Nova AI Wubi first" unless File.file?(schema)
hooks = {
  "engine/processors/@before 0" => "lua_processor@*nova_glimmer*keys",
  "engine/segmentors/@before 0" => "lua_segmentor@*nova_glimmer*segment",
  "engine/translators/@before 0" => "lua_translator@*nova_glimmer*translate"
}
def atomic(path, bytes, perm)
  Tempfile.create(".english-stage", File.dirname(path)) do |file|
    file.binmode
    file.write(bytes)
    file.flush
    file.chmod(perm)
    File.rename(file.path, path)
  end
end
custom = File.join(directory, "nova_ai_wubi.custom.yaml")
lock = File.join(directory, ".nova-glimmer-install.lock")
File.open(lock, File::RDWR | File::CREAT, 0600) do |guard|
  guard.flock(File::LOCK_EX)
  original = File.binread(custom) if File.exist?(custom)
  doc = original ? YAML.safe_load(original) : {}
  doc ||= {}
  abort "Invalid custom configuration" unless doc.is_a?(Hash)
  patch = doc["patch"] ||= {}
  abort "Invalid schema patch" unless patch.is_a?(Hash)
  hooks.each do |key, value|
    if mode == "enable"
      abort "Conflicting customization at #{key}" if patch.key?(key) && patch[key] != value
      patch[key] = value
    else
      patch.delete(key) if patch[key] == value
    end
  end
  files = {}
  begin
    if mode == "enable"
      lua = File.join(directory,"lua")
      FileUtils.mkdir_p(lua)
      FileUtils.mkdir_p(File.join(lua,"nova_glimmer_data"))
      resources = %w[english.tsv english-misspellings.tsv lm-en.qj].map { |f| "nova_glimmer_data/#{f}" }
      (resources + %w[nova_glimmer_english.so nova_glimmer.lua]).each do |name|
        dest = File.join(lua,name)
        files[dest] = File.file?(dest) ? File.binread(dest) : nil
        atomic(dest, File.binread(File.join(source,"lua",name)), name.end_with?(".so") ? 0755 : 0644)
      end
    end
    if original && mode == "enable" && !File.exist?(custom+".before-glimmer")
      atomic(custom+".before-glimmer", original, 0600)
    end
    atomic(custom, YAML.dump(doc), 0600)
    # Rime timestamps have one-second precision. A fresh output directory
    # also handles immediate retries after enabling or disabling the overlay.
    Dir.mktmpdir(".nova-glimmer-build",directory) do |stage|
      ok = system(File.join(base,"MacOS/rime_deployer"), "--compile", schema, directory,
                  File.join(base,"SharedSupport"), stage)
      raise "Rime schema build failed" unless ok
      filename = "nova_ai_wubi.schema.yaml"
      built = File.join(stage, filename)
      compiled = YAML.load_file(built).fetch("engine")
      hooks.each do |k,v|
        active = compiled.fetch(k.split("/")[1]).first == v
        raise "English hook verification failed" unless active == (mode=="enable")
      end
      atomic(File.join(directory,"build",filename),File.binread(built),0644)
    end
  rescue => error
    files.each { |f,b| b ? atomic(f,b,f.end_with?(".so") ? 0755 : 0644) : FileUtils.rm_f(f) }
    original ? atomic(custom,original,0600) : FileUtils.rm_f(custom)
    abort error.message
  end
end

# encoding: UTF-8
require 'tempfile'
require 'open3'
module NovaWords
  NAME = 'wubi86_jidian_user.dict.yaml'
  HEADER = "---\nname: wubi86_jidian_user\nversion: '1'\nsort: original\n...\n"
  def self.rows(file)
    body=false
    file.each_line do |line|
      unless body
        body = line.strip == '...'
        next
      end
      next if line.start_with?('#')
      text,code=line.chomp.split("\t",3)
      yield text,code if code && /\A[a-y]{1,4}\z/.match?(code)
    end
    raise "词库缺少数据起始标记（...）" unless body
  end
  def self.propose(directory,word)
    letters=word.each_char.to_a
    chars=letters.uniq.map{|c| [c,'']}.to_h
    found=nil
    %w[wubi86_jidian_user.dict.yaml wubi86_jidian.dict.yaml wubi86_jidian_extra.dict.yaml].each do |name|
      path=File.join(directory,name)
      next unless File.file?(path)
      File.open(path,'r:utf-8') do |f|
        rows(f) do |term,code|
          found ||= code if term==word
          chars[term]=code if chars.key?(term) && chars[term].size<code.size
        end
      end
      return found if found
    end
    parts=case letters.size
    when 1 then [[letters[0],4]]
    when 2 then letters.map{|c| [c,2]}
    when 3 then [[letters[0],1],[letters[1],1],[letters[2],2]]
    else [letters[0],letters[1],letters[2],letters[-1]].map{|c| [c,1]}
    end
    return nil unless parts.all?{|c,n| chars[c].size>=n}
    parts.map{|c,n|chars[c][0,n]}.join
  end
  def self.save(directory,word,code)
    raise "请选择单行字词" if word.empty? || word.start_with?('#') || word.match?(/[[:cntrl:]]/)
    raise "五笔编码应为 1 至 4 个小写字母 a–y" unless /\A[a-y]{1,4}\z/.match?(code)
    target=File.join(directory,NAME)
    File.open(target+'.lock',File::RDWR|File::CREAT,0600) do |lock|
      lock.flock(File::LOCK_EX)
      content=File.exist?(target) ? File.read(target,encoding:'utf-8') : HEADER
      rows(content){|term,c| return false if term==word && c==code}
      Tempfile.create('.nova-words',directory) do |tmp|
        tmp.binmode
        tmp.chmod(File.exist?(target) ? File.stat(target).mode & 0777 : 0600)
        tmp.write(content)
        tmp.write("\n") unless content.end_with?("\n")
        tmp.write("#{word}\t#{code}\n")
        tmp.flush
        tmp.fsync
        File.rename(tmp.path,target)
      end
    end
    true
  end
  def self.dialog(script,*args)
    Open3.capture3('/usr/bin/osascript','-',*args,stdin_data:"on run argv\n#{script}\nend run")
  end
  def self.main
    dir=File.join(Dir.home,'Library/NovaSquirrel')
    raise '请先安装 Nova AI 五笔。' unless File.file?(File.join(dir,'nova_ai_wubi.schema.yaml'))
    # WordService sends Data(selection.utf8), regardless of the launch locale.
    word=STDIN.binmode.read.force_encoding(Encoding::UTF_8)
    raise '选中文字的编码无效，请重新选择。' unless word.valid_encoding?
    word=word.strip
    raise '请选中一个单行字词（最多 64 个字符）。' if word.empty? || word.size>64 || word.start_with?('#') || word.match?(/[[:cntrl:]]/)
    code=propose(dir,word)
    if !code
      answer,error,status=dialog('return text returned of (display dialog ("为「" & item 1 of argv & "」输入五笔编码：") default answer "" with title "Nova 五笔造词")',word)
      return if !status.success? && error.include?('-128')
      raise '无法打开编码输入框' unless status.success?
      code=answer.force_encoding(Encoding::UTF_8).strip
    end
    added=save(dir,word,code)
    if added
      ok=system('/Library/Input Methods/NovaSquirrel.app/Contents/MacOS/Squirrel','--reload',out:File::NULL)
      raise '词条已保存。请在 Nova 菜单点「重新加载设置」。' unless ok
    end
    message="#{added ? '已加入' : '已收录'}：#{word}　#{code}"
    dialog('display notification (item 1 of argv) with title "Nova 五笔造词"',message)
  end
end
if $PROGRAM_NAME==__FILE__
  begin
    NovaWords.main
  rescue StandardError => e
    NovaWords.dialog('display alert "Nova 五笔造词" message (item 1 of argv)', e.message)
    exit 1
  end
end

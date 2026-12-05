local M = {}
local panel=require("nova_wubi_panel")
local root = "/Library/Input Methods/NovaSquirrel.app/Contents/"
local directory = rime_api.get_user_data_dir()
local model_path = root .. "SharedSupport/nova_lm/gpt2.gguf"
local backend = root .. "Frameworks/rime-plugins/nova-lm/libggml-cpu-apple_m4.so"
local score_model = package.loadlib(directory .. "/lua/nova_wubi_score.so", "wubi_score")
local counts_file=directory.."/jidian_context.tsv"
local native_frequency=package.loadlib(directory.."/lua/nova_wubi_score.so","wubi_frequency")
local lexicon, prefix, wordfreq, pairfreq, learned
local phrase_completion = {}
local repairs, option_cache = {}, {}
local repair_count = 0

local function frequency(text)
    if native_frequency then return native_frequency(counts_file,"w",text) end
    return wordfreq[text] or 0
end

local function add(index, code, text)
    local list = index[code]
    if not list then list = {}; index[code] = list end
    for _, item in ipairs(list) do if item == text then return end end
    list[#list+1] = text
end

local function load()
    if lexicon then return end
    lexicon, prefix, wordfreq, pairfreq, learned = {}, {}, {}, {}, {}
    for _, name in ipairs({"wubi86_jidian_user", "wubi86_jidian", "wubi86_jidian_extra"}) do
        local file = io.open(directory .. "/" .. name .. ".dict.yaml")
        if file then
            local body = false
            for line in file:lines() do
                if body then
                    local text, code = line:match("^([^#\t]+)\t([a-y]+)")
                    if text and #code <= 4 then
                        add(lexicon,code,text)
                        if utf8.len(text)>1 then
                            for n=1,#code-1 do
                                local head=code:sub(1,n)
                                if not phrase_completion[head] then phrase_completion[head]=code end
                            end
                        end
                        if #code > 2 and utf8.len(text) == 1 then add(prefix,code:sub(1,2),text) end
                    end
                elseif line:match("^%.%.%.") then body = true end
            end
            file:close()
        end
    end
    local file = not native_frequency and io.open(counts_file)
    if file then
        for line in file:lines() do
            local k,t,n = line:match("^(%w)\t([^\t]+)\t(%d+)$")
            if k=="w" then wordfreq[t]=tonumber(n) elseif k=="b" then pairfreq[t]=tonumber(n) end
        end
        file:close()
    end
    file = io.open(directory .. "/nova_wubi_choices.tsv")
    if file then
        for line in file:lines() do learned[line]=(learned[line] or 0)+1 end
        file:close()
    end
end

local function options(code,marked)
    local key=code..(marked and ";" or "")
    if option_cache[key] then return option_cache[key] end
    local result, seen = {}, {}
    local function append(list,completion)
        for i,text in ipairs(list or {}) do
            if not seen[text] then
                seen[text]=true
                local count = learned[code.."\t"..text] or 0
                local prior = 0.46*math.log(1+frequency(text))
                    - (completion and 1.05 or 0.9*math.log(i)) + 1.4*math.log(1+count)
                result[#result+1]={text=text, prior=prior, order=#result+1}
            end
        end
    end
    append(lexicon[code],false)
    if marked and #code==2 then append(prefix[code],true) end
    table.sort(result,function(a,b)
        return a.prior>b.prior or (a.prior==b.prior and a.order<b.order)
    end)
    option_cache[key]=result
    return result
end

-- Offer a single edit only for an otherwise unmapped block. For four/five
-- letters, keep a complete four-key code on the corrected side.
local function repair(code)
    if repairs[code] then return repairs[code] end
    local found, seen = {}, {}
    local function consider(key)
        if #key < 2 or #key>4 or not lexicon[key] or seen[key] then return end
        seen[key]=true
        for _,v in ipairs(options(key,false)) do
            found[#found+1]={text=v.text,prior=v.prior-2.5,order=#found+1,fix=key}
        end
    end
    for i=1,#code+1 do
        local left,right=code:sub(1,i-1),code:sub(i)
        if #code<=3 then
            for b=97,121 do consider(left..string.char(b)..right) end
        end
        if i<=#code then
            if #code>=3 then consider(left..right:sub(2)) end
            for b=97,121 do consider(left..string.char(b)..right:sub(2)) end
        end
    end
    table.sort(found,function(a,b)return a.prior>b.prior or (a.prior==b.prior and a.order<b.order) end)
    local unique, used = {}, {}
    for _,v in ipairs(found) do
        if not used[v.text] then unique[#unique+1]=v; used[v.text]=true end
        if #unique==12 then break end
    end
    if repair_count>=256 then repairs={}; repair_count=0 end
    repairs[code]=unique; repair_count=repair_count+1
    return unique
end

local function append_codes(out,input,correct,offset)
    for start,run,mark in input:gmatch("()([a-y]+)(;?)") do
        local pos=1
        while pos<=#run do
            local n=math.min(4,#run-pos+1)
            local code=run:sub(pos,pos+n-1)
            -- An unmapped four-key block followed by one extra letter at a
            -- boundary may be a five-key misspelling of a full code.
            if correct and #run-pos+1==5 and not lexicon[code] then
                local five=run:sub(pos)
                if #repair(five)>0 then n,code=5,five end
            end
            local marked=mark==";" and pos+n>#run
            local choices=options(code,marked and not lexicon[code])
            if #choices==0 and correct then choices=repair(code) end
            if #choices==0 then return nil end
            local first=offset+start+pos-2
            out[#out+1]={code=code,first=first,last=first+n+(marked and 1 or 0),
                choices=choices}
            pos=pos+n
        end
    end
    return true
end

-- Choose exact-code boundaries before resolving same-code alternatives.
-- Each transition consumes at most four letters. Penalize extra segments
-- because even a single letter usually has a high-frequency candidate.
local function phrase_choices(code)
    local list={}
    for _,v in ipairs(options(code,false)) do
        if utf8.len(v.text)>1 and not v.text:match("^%w+$") then list[#list+1]=v end
    end
    return list
end

local function exact_groups(input,pinned,strict,mark,offset,relaxed,at_end)
    offset=offset or 0
    -- A delimited dictionary code is one block, including when the same
    -- code has both word and character entries. Respect existing Tab pins.
    if strict and mark and lexicon[input] then
        local compatible=true
        for at,pin in pairs(pinned) do
            if at<offset+#input and at+#pin.code>offset and
                (at~=offset or pin.code~=input) then
                compatible=false
                break
            end
        end
        if compatible then
            return {{first=0,last=#input,code=input,choices=options(input,false)}}
        end
    end
    local best={[0]={score=0}}
    for stop=1,#input do
        for size=math.min(4,stop),1,-1 do
            local start=stop-size
            local code=input:sub(start+1,stop)
            if best[start] and lexicon[code] then
                local allowed=true
                for at,pin in pairs(pinned) do
                    if start+offset<at+#pin.code and stop+offset>at and (start+offset~=at or code~=pin.code) then
                        allowed=false; break
                    end
                end
                if allowed then
                    local opts=options(code,false)
                    if strict then
                        if size==1 then
                            local chars={}
                            if stop==#input and (mark or (relaxed and at_end)) then
                                for _,v in ipairs(opts) do
                                    if utf8.len(v.text)==1 then chars[#chars+1]=v end
                                end
                            end
                            opts=chars
                        elseif not (mark and stop==#input) then
                            if relaxed then
                                local chinese={}
                                for _,v in ipairs(opts) do
                                    if not v.text:match("^%w+$") then chinese[#chinese+1]=v end
                                end
                                opts=chinese
                            else
                                opts=phrase_choices(code)
                            end
                        end
                    end
                    if #opts>0 then
                        local value=best[start].score+opts[1].prior-9
                        if size==4 and not relaxed then value=value+2 end
                        if relaxed and size==1 and not mark then value=value-1 end
                        if not best[stop] or value>best[stop].score then
                            best[stop]={score=value,code=code,first=start,last=stop,choices=opts}
                        end
                    end
                end
            end
        end
    end
    if not best[#input] then return nil end
    local groups,at={},#input
    while at>0 do
        local item=best[at]
        table.insert(groups,1,item)
        at=item.first
    end
    return groups
end

local function alternatives(input)
    local dp={[0]={{score=0}}}
    for j=1,#input do
        local pool={}
        for n=math.min(4,j),1,-1 do
            local code=input:sub(j-n+1,j)
            if lexicon[code] then
                local opts=options(code,false)
                for _,prev in ipairs(dp[j-n] or {}) do
                    pool[#pool+1]={prev=prev, code=code, choices=opts, first=j-n,last=j,
                        score=prev.score+opts[1].prior-9+(n==4 and 2 or 0), order=#pool+1}
                end
            end
        end
        table.sort(pool,function(a,b)return a.score>b.score or (a.score==b.score and a.order<b.order) end)
        dp[j]={table.unpack(pool,1,math.min(3,#pool))}
    end
    return dp[#input]
end

local function blocks(input,correct,automatic,pinned,strict)
    if strict and #input<=4 and lexicon[input] then
        return {{code=input,first=0,last=#input,choices=options(input,false)}}
    end
    if not strict and automatic and #input>4 and input:match("^[a-y]+$") then
        local exact=exact_groups(input,pinned)
        if exact then return exact end
    end
    local out,pos={},1
    while pos<=#input do
        local c=input:sub(pos,pos)
        if c=="`" or c:match("[A-Z]") then
            local first,stop,nextpos
            if c=="`" then
                first=pos+1
                stop=input:find("`",first,true) or #input+1
                nextpos=stop+1
            else
                first=pos
                stop=input:find("[^A-Z0-9]",pos+1) or #input+1
                nextpos=stop
            end
            if first<stop then
                local text=input:sub(first,stop-1)
                out[#out+1]={literal=true,code=text,first=first-1,last=stop-1,
                    choices={{text=text,prior=0}}}
            end
            pos=nextpos
        else
            local stop=input:find("[`A-Z]",pos+1) or #input+1
            local run=input:sub(pos,stop-1)
            if not run:match("^[a-y;]+$") then return nil end
            if strict then
                for at,letters,mark in run:gmatch("()([a-y]+)(;?)") do
                    local offset=pos+at-2
                    local gs=exact_groups(letters,pinned,true,mark==";",offset)
                    local at_end=offset+#letters==#input
                    if not gs then
                        gs=exact_groups(letters,pinned,true,mark==";",offset,true,at_end)
                    end
                    if not gs then return nil end
                    for i,b in ipairs(gs) do
                        b.first=b.first+offset
                        b.last=b.last+offset+(i==#gs and mark==";" and 1 or 0)
                        out[#out+1]=b
                    end
                end
            elseif not append_codes(out,run,correct,pos-1) then return nil end
            pos=stop
        end
    end
    return out
end

local function rank(paths)
    table.sort(paths,function(a,b)return a.score>b.score or (a.score==b.score and a.order<b.order) end)
end

local function extend(paths,block,pin)
    local nextpaths,seen={},{}
    for _,path in ipairs(paths) do
        for i,v in ipairs(block.choices) do
            if i>12 and not pin then break end
            if not pin or pin==v.text then
                local text=path.text..v.text
                if not seen[text] then
                    seen[text]=true
                    local first=v.text:sub(1,(utf8.offset(v.text,2) or #v.text+1)-1)
                    local weight=(path.long or utf8.len(v.text)>1) and 0.36 or 0.95
                    local key=path.last..first
                    local count=native_frequency and native_frequency(counts_file,"p",key) or pairfreq[key] or 0
                    local bonus=weight*math.log(1+count)
                    local words={table.unpack(path.words)}
                    words[#words+1]=v.text
                    nextpaths[#nextpaths+1]={text=text,words=words,order=#nextpaths+1,
                        last=v.text:sub(utf8.offset(v.text,-1)),long=utf8.len(v.text)>1,
                        score=path.score+v.prior+bonus, fixed=path.fixed or v.fix}
                end
                if pin then break end
            end
        end
    end
    rank(nextpaths)
    while #nextpaths>12 do table.remove(nextpaths) end
    return nextpaths
end

-- Rime creates separate processor and translator environments. The processor
-- owns editing state and sends pins through context properties.
local function pins(ctx)
    local p={}
    for first,code,text in ctx:get_property("wubi_pins"):gmatch("(%d+):([a-y]+):([^\n]+)") do
        p[tonumber(first)]={code=code,text=text}
    end
    return p
end
local function save_pins(ctx,p)
    local lines={}
    for first,v in pairs(p) do lines[#lines+1]=first..":"..v.code..":"..v.text end
    ctx:set_property("wubi_pins",table.concat(lines,"\n"))
end
local function previous_focus(ctx)
    return tonumber(ctx:get_property("wubi_focus")) or 0
end
-- Share the winning exact-code layout between the processor and translator.
local function displayed_groups(ctx,input)
    if ctx:get_option("wubi_phrase_only") or ctx:get_property("wubi_layout_input")~=input then return end
    local items,at={},0
    for code in (ctx:get_property("wubi_layout_codes") or ""):gmatch("[a-y]+") do
        items[#items+1]={code=code,first=at,last=at+#code,choices=options(code,false)}
        at=at+#code
    end
    if at==#input and at>0 then return items end
end

local function clear(ctx)
    ctx:set_property("wubi_layout_input","")
    ctx:set_property("wubi_focus","")
    ctx:set_property("wubi_pins","")
    ctx:set_property("wubi_panel_input","")
    ctx:set_property("wubi_panel_tree","")
    ctx:set_property("nova_tree","")
    ctx:set_property("nova_tree_input","")
end

function M.init(env)
    load()
    env.update=env.engine.context.update_notifier:connect(function(ctx)
        if not ctx:is_composing() then clear(ctx) end
    end)
end
function M.fini(env)
    if env.update then env.update:disconnect() end
end

local calendar_formats={
    date={"%Y-%m-%d","%Y年%m月%d日","%Y.%m.%d","%Y/%m/%d","%m-%d-%Y"},
    time={"%H:%M","%Y%m%d%H%M%S","%H:%M:%S"},
    datetime={"%Y-%m-%d %H:%M:%S"},
}
local days={"日","一","二","三","四","五","六"}
local weekdays={"Sunday","Monday","Tuesday","Wednesday","Thursday","Friday","Saturday"}
local months={"January","February","March","April","May","June","July","August","September","October","November","December"}

local function calendar(input,seg)
    local formats=calendar_formats[input]
    if not formats and input~="week" and input~="month" and input~="timestamp" then return end
    local now=os.time()
    local function offer(text,comment)
        yield(Candidate("wubi_calendar",seg._start,seg._end,text,comment or ""))
    end
    if formats then
        for _,format in ipairs(formats) do offer(os.date(format,now)) end
    elseif input=="week" then
        local i=os.date("*t",now).wday
        offer("周"..days[i])
        offer("星期"..days[i])
        offer(weekdays[i])
        offer(weekdays[i]:sub(1,3),"缩写")
    elseif input=="month" then
        local name=months[os.date("*t",now).month]
        offer(name)
        if #name>3 then offer(name:sub(1,3),"缩写") end
    else
        offer(tostring(now))
    end
end

function M.func(input,seg,env)
    if not (seg:has_tag("abc") or seg:has_tag("wubi_mixed")) then return end
    local ctx=env.engine.context
    if input==ctx.input and seg._start==0 and not ctx:get_option("ascii_mode") then
        calendar(input,seg)
    end
    local groups=(previous_focus(ctx)>0 and displayed_groups(ctx,input)) or blocks(input,ctx:get_option("wubi_repair"),ctx:get_option("wubi_auto_split"),pins(ctx),ctx:get_option("wubi_phrase_only"))
    -- Complete only the unfinished final code. Keep every preceding
    -- segment subject to the ordinary sentence rules.
    local preview=false
    if not groups and ctx:get_option("wubi_phrase_only") then
        local suffix=input:match("([a-y]+)$") or ""
        for n=1,math.min(3,#suffix) do
            local tail=suffix:sub(-n)
            local completion=phrase_completion[tail]
            if completion then
                local full=input:sub(1,#input-n)..completion
                local trial=blocks(full,false,true,pins(ctx),true)
                local last=trial and trial[#trial]
                if last and last.first==#input-n and last.code==completion then
                    last.code=tail
                    last.last=#input
                    groups=trial
                    preview=true
                    break
                end
            end
        end
    end
    if not groups or #groups==0 then return end
    local chosen=pins(ctx)
    local current, previous, same={}, env.previous or {}, true
    local focus=previous_focus(ctx)
    -- Nova's ordinary menu exposes all same-code candidates and handles
    -- paging and number keys itself. A lone tree chip hides this list.
    local single=groups[1]
    if #groups==1 and not single.literal and #single.choices>1
        and focus==0 and not chosen[single.first] then
        ctx:set_property("wubi_panel_input","")
        ctx:set_property("wubi_ranked","0")
        for _,option in ipairs(single.choices) do
            local c=Candidate("wubi_single",seg._start,seg._end,option.text,
                preview and "补全" or option.fix and "纠 "..option.fix or "")
            c.preedit=input
            yield(c)
        end
        return
    end
    local paths={{text="",last="",words={},score=0,order=0}}
    for i,b in ipairs(groups) do
        local selected=chosen[b.first]
        local pin=selected and selected.code==b.code and selected.text or nil
        local old=previous[i]
        same=same and old and old.options==b.choices and old.pin==pin
        paths=same and old.paths or extend(paths,b,pin)
        current[i]={options=b.choices,pin=pin,paths=paths}
    end
    env.previous=current
    paths={table.unpack(paths)}
    if not ctx:get_option("wubi_phrase_only") and ctx:get_option("wubi_ai") and ctx:get_option("wubi_auto_split") and input:match("^[a-y]+$") and #input>4 and not next(chosen) and focus==0 then
        local variants=alternatives(input)
        local seen={}
        for _,v in ipairs(paths) do seen[v.text]=true end
        for i=2,#variants do
            local tail=variants[i]
            local gs={}
            while tail.prev do table.insert(gs,1,tail); tail=tail.prev end
            local beam={{text="",last="",words={},score=0,order=0}}
            for _,b in ipairs(gs) do beam=extend(beam,b,nil) end
            if beam[1] and not seen[beam[1].text] then
                local v=beam[1];v.layout=gs;seen[v.text]=true
                table.insert(paths,math.min(#paths+1,i+1),v)
            end
        end
    end
    local use_model=not preview and score_model and ctx:get_option("wubi_ai") and #paths>1 and #groups>1
    local baseline=paths[1].words
    local ranked=false
    if use_model then
        local reordered={}
        for i=1,math.min(5,#paths) do
            local path=paths[i]
            local model_text=path.text
            if input:find("[`A-Z]") then
                local parts={}
                for j,b in ipairs(groups) do parts[j]=b.literal and "，" or path.words[j] end
                model_text=table.concat(parts)
            end
            local prob,err=score_model(model_path,backend,model_text)
            if not prob then log.error("Nova AI Wubi: "..tostring(err)); break end
            reordered[i]={order=i,score=prob+0.15*path.score/#(path.layout or groups), path=path}
        end
        if #reordered>0 then
            ranked=true
            rank(reordered)
            for i,v in ipairs(reordered) do paths[i]=v.path end
        end
    end
    groups=paths[1].layout or groups
    if input:match("^[a-y]+$") and #input>4 and ctx:get_option("wubi_auto_split") then
        local codes={}
        for i,b in ipairs(groups) do codes[i]=b.code end
        ctx:set_property("wubi_layout_codes",table.concat(codes," "))
        ctx:set_property("wubi_layout_input",input)
    else
        ctx:set_property("wubi_layout_input","")
    end
    local status=ranked and "1" or "0"
    if ctx:get_property("wubi_ranked")~=status then ctx:set_property("wubi_ranked",status) end
    if not preview and (focus>0 or not ctx:get_option("wubi_live_menu"))
        and seg._start==0 and seg._end==#ctx.input then
        ctx:set_property("wubi_panel_tree",panel.tree(groups,paths[1].words,chosen,focus,baseline,ctx:get_option("wubi_striped")))
        ctx:set_property("wubi_panel_input",input)
    else
        ctx:set_property("wubi_panel_input","")
    end
    if focus>0 and groups[focus] then
        local b=groups[focus]
        for i=1,math.min(9,#b.choices) do
            local option=b.choices[i]
            local c=Candidate("wubi_local",seg._start,seg._end,option.text,"〔"..b.code.."〕")
            c.preedit=input; yield(c)
        end
    else
        local _,markers=input:gsub("`","")
        for _,path in ipairs(paths) do
            local hint=preview and "补全" or markers%2==1 and "英文 · 再按 ` 返回五笔" or (path.fixed and ("纠 "..path.fixed) or "")
            local c=Candidate("wubi_sentence",seg._start,seg._end,path.text,hint)
            c.preedit=input
            yield(c)
        end
    end
end

function M.keys(key,env)
    if key:release() or key:ctrl() or key:alt() or key:super() then return 2 end
    local ctx=env.engine.context
    if ctx:get_option("ascii_mode") then return 2 end
    local k=key.keycode
    local raw=ctx.input
    local mixed=raw:find("[`A-Z]")
    local before=raw:sub(1,ctx.caret_pos)
    local _,markers=before:gsub("`","")
    local inside=markers%2==1
    -- Absolute offsets of pins after an insertion or deletion may shift.
    if ctx.caret_pos<#raw or k==0xff08 or k==0xffff then
        local limit=ctx.caret_pos-(k==0xff08 and 1 or 0)
        local p=pins(ctx)
        for first,v in pairs(p) do if first+#v.code>limit then p[first]=nil end end
        save_pins(ctx,p)
    end
    local can_start=mixed or raw:match("^[a-y;]*$")
    local capital=k>=65 and k<=90
    local digit=k>=48 and k<=57 and previous_focus(ctx)==0 and before:match("[A-Z][A-Z0-9]*$")
    if (can_start and (k==96 or capital or digit)) or
        (inside and k>=32 and k<=126) then
        ctx:set_property("wubi_focus","")
        ctx:push_input(string.char(k))
        return 1
    end
    if not ctx:is_composing() then
        if k~=59 or key:shift() then return 2 end
        env.engine:commit_text(ctx:get_option("ascii_punct") and ";" or "；")
        return 1
    end
    if not mixed and not raw:match("^[a-y;]+$") then return 2 end
    local focus=previous_focus(ctx)
    if k==0xff09 or k==0xfe20 or focus>0 then
        local groups=displayed_groups(ctx,ctx.input) or blocks(ctx.input,ctx:get_option("wubi_repair"),ctx:get_option("wubi_auto_split"),pins(ctx),ctx:get_option("wubi_phrase_only"))
        if not groups or #groups==0 then return 2 end
        if k==0xff09 or k==0xfe20 then
            local backwards=key:shift() or k==0xfe20
            if focus==0 then focus=backwards and #groups or 1
            else focus=(focus-1+(backwards and -1 or 1))%#groups+1 end
            local start=focus
            while groups[focus].literal do
                focus=(focus-1+(backwards and -1 or 1))%#groups+1
                if focus==start then return 1 end
            end
            ctx:set_property("wubi_focus",tostring(focus))
            ctx:refresh_non_confirmed_composition()
            return 1
        end
        if focus>0 then
            local b=groups[focus]
            if k>=49 and k<=57 and b then
                local selected=b.choices[k-48]
                if selected then
                    local p=pins(ctx)
                    p[b.first]={code=b.code,text=selected.text}
                    save_pins(ctx,p)
                    local id=b.code.."\t"..selected.text
                    local f=io.open(directory.."/nova_wubi_choices.tsv","a")
                    if f then
                        f:write(id,"\n"); f:close(); learned[id]=(learned[id] or 0)+1
                        option_cache[b.code]=nil; option_cache[b.code..";"]=nil
                        repairs={}; repair_count=0
                    end
                end
                ctx:set_property("wubi_focus",""); ctx:refresh_non_confirmed_composition()
                return 1
            end
            ctx:set_property("wubi_focus",""); ctx:refresh_non_confirmed_composition()
            if k==0xff1b then return 1 end
        end
    end
    if k==59 and ctx.input:sub(-1)==";" then return 1 end
    if mixed and ((k>=97 and k<=121) or k==59) then
        ctx:push_input(string.char(k))
        return 1
    end
    if k==44 or k==46 then
        if ctx:get_selected_candidate() then ctx:commit() end
    end
    return 2
end
return M

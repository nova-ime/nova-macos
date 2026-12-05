local M = {}
local native_query = package.loadlib(rime_api.get_user_data_dir().."/lua/nova_glimmer_english.so","nova_glimmer_query")

local data_dir=rime_api.get_user_data_dir().."/lua/nova_glimmer_data"
local function query(word,earlier,previous)
    return native_query(word,earlier,previous,data_dir)
end

local loaded
local function available()
    if loaded==nil then loaded=native_query~=nil and query("","","")~=nil end
    return loaded
end

local function reset(env)
    env.previous,env.earlier,env.last_time=nil,nil,nil
end

local function clear_prediction(ctx)
    ctx:set_property("nova_en_prediction","")
end

local function finish(env,word,space,prefix)
    local ctx=env.engine.context
    ctx:clear()
    clear_prediction(ctx)
    env.earlier,env.previous=env.previous,word:lower()
    env.last_time=os.time()
    local nextword=space and query("",env.earlier or "",env.previous) or ""
    if space and nextword and nextword~="" then
        -- The real, pending space is safe even if macOS commits raw text
        -- while the user changes applications.
        env.engine:commit_text((prefix or "")..word)
        ctx:set_property("nova_en_prediction",nextword)
        ctx:push_input(" ")
    else
        env.engine:commit_text((prefix or "")..word..(space and " " or ""))
    end
end

function M.segment(seg,env)
    local ctx=env.engine.context
    if not ctx:get_option("ascii_mode") or not available() or seg:get_current_start_position()~=0 then return true end
    if ctx.input=="" then return true end
    local block=Segment(0,#ctx.input)
    block.tags=Set{"nova_glimmer"}
    seg:add_segment(block)
    return false
end

function M.translate(input,seg,env)
    if not seg:has_tag("nova_glimmer") then return end
    local ctx=env.engine.context
    if input==" " then
        local word=ctx:get_property("nova_en_prediction")
        if word~="" then
            local c=Candidate("en_prediction",seg._start,seg._end," ","⇥ "..word)
            c.preedit=" "
            yield(c)
        end
        return
    end
    local words=query(input,ctx:get_property("nova_en_earlier"),ctx:get_property("nova_en_previous")) or ""
    if words=="" then words=input end
    for word in words:gmatch("[^\n]+") do
        local c=Candidate("en_word",seg._start,seg._end,word,"")
        c.preedit=input
        yield(c)
    end
end

function M.keys(key,env)
    local ctx=env.engine.context
    if not ctx:get_option("ascii_mode") or not available() then
        reset(env)
        return 2
    end
    local k=key.keycode
    local raw=ctx.input
    local prediction=raw==" " and ctx:get_property("nova_en_prediction") or ""
    if env.last_time and os.time()-env.last_time>5 then reset(env) end
    if k==0xffe1 or k==0xffe2 then
        if key:release() and env.shift_used then
            env.shift_used=false
            return 1
        end
        if not key:release() then env.shift_used=false end
        if key:release() then reset(env) end
        return 2
    end
    if key:release() then return 2 end
    if key:shift() then env.shift_used=true end
    if prediction~="" then
        if k==0xff09 and not key:shift() and not key:ctrl() and not key:alt() and not key:super() and env.last_time then
            finish(env,prediction,true," ")
            return 1
        end
        ctx:clear()
        clear_prediction(ctx)
        if k==0xff08 then reset(env); return 1 end
        env.engine:commit_text(" ")
        raw=""
    end
    if key:ctrl() or key:alt() or key:super() then
        if raw~="" then ctx:clear(); env.engine:commit_text(raw) end
        reset(env)
        return 2
    end
    if (k>=65 and k<=90) or (k>=97 and k<=122) or (k==39 and raw~="") then
        ctx:set_property("nova_en_earlier",env.earlier or "")
        ctx:set_property("nova_en_previous",env.previous or "")
        ctx:push_input(string.char(k))
        env.last_time=os.time()
        return 1
    end
    if raw=="" then
        if k==32 and env.previous then
            local nextword=query("",env.earlier or "",env.previous)
            if nextword and nextword~="" then
                ctx:set_property("nova_en_prediction",nextword)
                ctx:push_input(" ")
                return 1
            end
        end
        reset(env)
        return 2
    end
    if k==0xff08 then ctx:pop_input(1); return 1 end
    if k==0xff1b then ctx:clear(); reset(env); return 1 end
    if k==0xff52 or k==0xff54 then
        local s=ctx.composition:back()
        local idx=s.selected_index+(k==0xff52 and -1 or 1)
        if idx>=0 and s:get_candidate_at(idx) then s.selected_index=idx end
        return 1
    end
    local selected=ctx:get_selected_candidate()
    if k>=49 and k<=57 then
        local c=ctx.composition:back():get_candidate_at(k-49)
        if c then finish(env,c.text,false); return 1 end
    end
    if k==32 or k==0xff09 then
        finish(env,selected and selected.text or raw,k==32)
        return 1
    end
    if k==0xff0d then finish(env,raw,false); return 1 end
    ctx:clear()
    env.engine:commit_text(raw)
    reset(env)
    return 0
end
return M

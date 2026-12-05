local M={}
local sep=string.char(31)

-- Nova uses one tab-separated record per colored block. Offsets are
-- zero-based byte positions in the input, not positions in the Chinese text.
function M.tree(groups,words,pins,focus,baseline,striped)
    local lines={}
    for i,b in ipairs(groups) do
        local pin=pins[b.first]
        local locked=pin and pin.code==b.code and pin.text==words[i]
        local flags=locked and "1" or "0"
        if i==focus then
            flags=flags.."f"
        elseif not locked then
            if b.choices[1].fix then
                flags=flags.."u"
            elseif (striped and i%2==0) or (not striped and baseline[i]~=words[i]) then
                flags=flags.."c"
            end
        end
        flags=flags.."a0"
        local fields={flags,tostring(b.first),tostring(b.last),b.code,words[i]..sep}
        if i==focus and not b.literal then
            for j=1,math.min(9,#b.choices) do
                fields[#fields+1]=table.concat({b.choices[j].text,"",b.last,b.first},sep)
            end
        end
        lines[i]=table.concat(fields,"\t")
    end
    return table.concat(lines,"\n")
end

function M.func(input,env)
    local ctx=env.engine.context
    local iter,state=input:iter()
    local first=iter(state)
    local tree=""
    if first and (first.type=="wubi_sentence" or first.type=="wubi_local")
        and ctx:get_property("wubi_panel_input")==ctx.input then
        tree=ctx:get_property("wubi_panel_tree")
    end
    ctx:set_property("nova_tree_input",tree~="" and ctx.input or "")
    ctx:set_property("nova_tree",tree)
    if first then yield(first) end
    for c in iter,state do yield(c) end
end
return M

-- 仅作回放：由脚本在临时目录拼入图模块和当前音节表，不发布。
return {
    on_filter = function(cands, ctx)
        local info = nova.layout(ctx)
        if not info.is_quanpin or info.input:gsub("V", ""):find("%u")
            or info.input:find("`", 1, true) or info.pending or #info.raw > 16
            or #cands == 0 or cands[1].type == "english" or cands[1].type == "nova_phrase" then return cands end
        local blocks = nova.tree.blocks(ctx)
        if #blocks == 0 or blocks[1].from ~= 0 or blocks[#blocks].to ~= #info.input then return cands end
        local target, original = 1, ""
        for i, b in ipairs(blocks) do
            if b.aux or b.typo or b.pinned then return cands end
            if b.focused or b.overview then target = i end
            original = original .. b.text
        end
        local g = graph.new(info.raw, codes, {})
        if not g then return cands end
        local seen, alts, paths = {[original] = true}, {}, {}
        graph.paths(g, true, function(query, reading, path)
            if #path < 2 or #reading >= #info.input or seen[query] then return end
            seen[query] = true
            paths[#paths+1] = {query = query, count = #path, order = #paths+1}
        end)
        -- 先看完整双辅码，再按音节数和建图顺序排序，不能让多个单键猜测耗尽名额。
        table.sort(paths, function(a, b)
            local x, y = #a.query - 2*a.count, #b.query - 2*b.count
            if x ~= y then return x > y end
            if a.count ~= b.count then return a.count < b.count end
            return a.order < b.order
        end)
        for i = 1, math.min(#paths, 8) do
            local p = paths[i]
            for _, item in ipairs(nova.lookup(p.query, 3)) do
                if utf8.len(item.text) == p.count and not seen[item.text] then
                    seen[item.text] = true
                    item.from, item.to = 0, #info.input
                    alts[#alts + 1] = item
                end
            end
            if #alts > 0 then break end
        end
        if #alts > 0 then nova.tree.add_alts(ctx, target, alts) end
        return cands
    end,
}

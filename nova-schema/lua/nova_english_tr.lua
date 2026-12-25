-- nova_english_tr -- 中英混输的翻译器：整串是一个英文词时出这个词，排在哪里由 nova_english 过滤器定。
-- 它只是让菜单不空：双拼 will、api 这类解不出中文的输入，没有它菜单是空的，过滤器都不运行。
-- 双拼第一个音节就按错键时（小鹤 dbvege、自然码 syquii）同样解不出中文：出一个占位候选（typo_raw，文字是原样的字母），
-- 让 nova_sentences 列出改一个键的写法。
local english = require("nova_english")
local quanpin = require("nova_quanpin")

local function func(input, seg, env)
    local ctx = env.engine.context
    local typed = ctx:get_option("english") and english.typed(ctx)
    if seg.start == 0 and seg._end == #ctx.input and seg:has_tag("abc") and not seg:has_tag("date")
        and not (typed and english.has(typed)) and quanpin.broken_head(ctx) then
        local cand = Candidate("typo_raw", seg.start, seg._end, input, "")
        cand.quality = -200
        yield(cand)
    end
    if not ctx:get_option("english") or seg.start ~= 0 or seg._end ~= #ctx.input or seg:has_tag("date") then return end
    local word = english.typed(ctx)
    if english.has(word) then
        local cand = Candidate("english", seg.start, seg._end, word, "")
        cand.quality = -100
        yield(cand)
    end
end

return { func = func }

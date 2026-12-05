#include "runtime.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>
#include <fstream>
#include <dlfcn.h>
#include <memory>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <vector>

namespace {
constexpr int width=768, layers=12, heads=12, head_width=64, window=32;
using Vector=std::vector<float>;
using Context=std::unique_ptr<ggml_context,decltype(&ggml_free)>;
using Metadata=std::unique_ptr<gguf_context,decltype(&gguf_free)>;
struct Prefix {
    std::array<std::array<float,2*width>,layers> kv;
    Vector logprob;
};
struct Layer {
    Tensor an,ab,qkv,qb,attn,ob,fn,fb,up,ub,down,db;
};
class Model {
    Context weights{nullptr,ggml_free};
    std::vector<Layer> blocks;
    std::unordered_map<std::string,int> vocab;
    std::unordered_map<std::string,Prefix> cache;
    Tensor embedding,position,norm,bias;
    std::vector<char> arena;
    using Compute=int(*)(Ctx,ggml_cgraph*,int);
    Compute compute=nullptr;
    int vocab_size=0;
    int bos=0;
    Tensor weight(const std::string& name) {
        auto t=ggml_get_tensor(weights.get(),name.c_str());
        if (!t) throw std::runtime_error("Missing GPT-2 tensor "+name);
        return t;
    }
    Prefix forward(int token,const std::vector<const Prefix*>& past) {
        Context ctx(ggml_init({arena.size(),arena.data(),false}),ggml_free);
        auto c=ctx.get();
        auto row=[&](Tensor table,int id){
            auto index=ggml_new_tensor_1d(c,26,1); // GGML_TYPE_I32
            std::memcpy(ggml_get_data(index),&id,sizeof(id));
            return ggml_get_rows(c,table,index);
        };
        auto linear=[&](Tensor x,Tensor w,Tensor b){return ggml_add(c,ggml_mul_mat(c,w,x),b);};
        auto normalize=[&](Tensor x,Tensor w,Tensor b){
            return ggml_add(c,ggml_mul(c,ggml_norm(c,x,1e-5f),w),b);
        };
        int n=static_cast<int>(past.size());
        auto x=ggml_add(c,row(embedding,token),row(position,n));
        std::array<Tensor,layers> projections;
        for(int i=0;i<layers;i++){
            const auto &l=blocks[i];
            auto qkv=linear(normalize(x,l.an,l.ab),l.qkv,l.qb);
            projections[i]=qkv;
            auto head_tensor=[&](int part){
                auto t=ggml_view_2d(c,qkv,width,1,width*sizeof(float),part*width*sizeof(float));
                if(part && n){
                    auto preceding=ggml_new_tensor_2d(c,0,width,n);
                    auto data=static_cast<float*>(ggml_get_data(preceding));
                    for(int j=0;j<n;j++)
                        std::memcpy(data+j*width,past[j]->kv[i].data()+(part-1)*width,width*sizeof(float));
                    t=ggml_concat(c,preceding,t,1);
                }
                return ggml_permute(c,ggml_reshape_3d(c,t,head_width,heads,part?n+1:1),0,2,1,3);
            };
            auto q=head_tensor(0), k=head_tensor(1), v=head_tensor(2);
            auto prob=ggml_soft_max(c,ggml_scale(c,ggml_mul_mat(c,k,q),1.0f/std::sqrt(float(head_width))));
            auto vt=ggml_cont(c,ggml_permute(c,v,1,0,2,3));
            auto attended=ggml_cont(c,ggml_permute(c,ggml_mul_mat(c,vt,prob),0,2,1,3));
            x=ggml_add(c,x,linear(ggml_reshape_2d(c,attended,width,1),l.attn,l.ob));
            auto hidden=ggml_gelu(c,linear(normalize(x,l.fn,l.fb),l.up,l.ub));
            x=ggml_add(c,x,linear(hidden,l.down,l.db));
        }
        auto logits=ggml_mul_mat(c,embedding,normalize(x,norm,bias));
        auto graph=ggml_new_graph(c);
        ggml_build_forward_expand(graph,logits);
        if(compute(c,graph,4)!=0)throw std::runtime_error("CPU inference failed");
        Prefix result;
        for(int i=0;i<layers;i++){
            auto data=static_cast<float*>(ggml_get_data(projections[i]));
            std::copy_n(data+width,2*width,result.kv[i].begin());
        }
        auto data=static_cast<float*>(ggml_get_data(logits));
        float top=*std::max_element(data,data+vocab_size);
        double total=0;
        for(int i=0;i<vocab_size;i++)total+=std::exp(data[i]-top);
        float offset=top+std::log(total);
        result.logprob.assign(data,data+vocab_size);
        for(float &v:result.logprob)v-=offset;
        return result;
    }
public:
    Model(const char* path,const char* backend):arena(16*1024*1024){
        void* cpu=dlopen(backend,RTLD_NOW|RTLD_LOCAL);
        if(!cpu)throw std::runtime_error(dlerror());
        compute=reinterpret_cast<Compute>(dlsym(cpu,"ggml_graph_compute_with_ctx"));
        if(!compute)throw std::runtime_error("Missing ggml CPU runtime");
        Ctx raw=nullptr;
        Metadata meta(gguf_init_from_file(path,{false,&raw}),gguf_free);
        weights.reset(raw);
        if(!meta||!raw)throw std::runtime_error("Cannot open Nova GGUF");
        auto integer=[&](const char* name){
            auto id=gguf_find_key(meta.get(),name);
            if(id<0)throw std::runtime_error(name);
            return gguf_get_val_u32(meta.get(),id);
        };
        if(integer("gpt2.embedding_length")!=width||integer("gpt2.block_count")!=layers||
           integer("gpt2.attention.head_count")!=heads)throw std::runtime_error("Unsupported GPT-2 dimensions");
        auto key=gguf_find_key(meta.get(),"tokenizer.ggml.tokens");
        if(key<0)throw std::runtime_error("Missing tokenizer");
        vocab_size=gguf_get_arr_n(meta.get(),key);
        for(int i=0;i<vocab_size;i++)vocab.emplace(gguf_get_arr_str(meta.get(),key,i),i);
        bos=integer("tokenizer.ggml.bos_token_id");
        embedding=weight("token_embd.weight");position=weight("position_embd.weight");
        norm=weight("output_norm.weight");bias=weight("output_norm.bias");
        for(int i=0;i<layers;i++){
            auto w=[&](const char* s){return weight("blk."+std::to_string(i)+"."+s);};
            blocks.push_back({w("attn_norm.weight"),w("attn_norm.bias"),w("attn_qkv.weight"),w("attn_qkv.bias"),
                w("attn_output.weight"),w("attn_output.bias"),w("ffn_norm.weight"),w("ffn_norm.bias"),
                w("ffn_up.weight"),w("ffn_up.bias"),w("ffn_down.weight"),w("ffn_down.bias")});
        }
    }
    double score(const std::string& text){
        std::vector<int> tokens;
        for(size_t i=0;i<text.size();){
            size_t end=i+1;
            while(end<text.size() && (static_cast<unsigned char>(text[end])&0xc0)==0x80)end++;
            auto it=vocab.find(text.substr(i,end-i));
            tokens.push_back(it==vocab.end()?vocab.at("[UNK]"):it->second);
            i=end;
        }
        if(tokens.empty())return 0;
        if(tokens.size()>window)tokens.erase(tokens.begin(),tokens.end()-window);
        if(cache.size()+tokens.size()>160)cache.clear();
        std::vector<const Prefix*> past;
        std::string key;
        int previous=bos;
        double sum=0;
        for(int id:tokens){
            key.append(reinterpret_cast<const char*>(&previous),sizeof(previous));
            auto it=cache.find(key);
            if(it==cache.end())it=cache.emplace(key,forward(previous,past)).first;
            sum+=it->second.logprob[id];
            past.push_back(&it->second);
            previous=id;
        }
        return sum/tokens.size();
    }
};
}
extern "C" int wubi_score(lua_State* state){
    const char* file=luaL_checklstring(state,1,nullptr);
    const char* backend=luaL_checklstring(state,2,nullptr);
    const char* text=luaL_checklstring(state,3,nullptr);
    try {
        static Model model(file,backend);
        lua_pushnumber(state,model.score(text));
        return 1;
    }catch(const std::exception& e){
        lua_pushnil(state);lua_pushstring(state,e.what());return 2;
    }
}

// Keep the large statistical tables outside the Lua garbage-collected heap.
// The engine also uses these priors when neural ranking is disabled.
extern "C" int wubi_frequency(lua_State* state){
    const char* file=luaL_checklstring(state,1,nullptr);
    const char* kind=luaL_checklstring(state,2,nullptr);
    const char* key=luaL_checklstring(state,3,nullptr);
    using Counts=std::unordered_map<std::string,int>;
    static std::array<Counts,2> counts;
    static std::string loaded;
    if(loaded!=file){
        for(auto &map:counts)map.clear();
        std::ifstream input(file);
        std::string line;
        while(std::getline(input,line)){
            if(line.size()<5 || line[1]!='\t')continue;
            auto end=line.find('\t',2);
            if(end==std::string::npos)continue;
            counts[line[0]=='w'?0:1].emplace(line.substr(2,end-2),std::atoi(line.c_str()+end+1));
        }
        loaded=file;
    }
    const auto &map=counts[kind[0]=='w'?0:1];
    auto it=map.find(key);
    lua_pushnumber(state,it==map.end()?0:it->second);
    return 1;
}

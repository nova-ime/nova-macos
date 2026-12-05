// Public C ABI subset used from the ggml and Lua libraries shipped with Nova 1.0.4.
#pragma once
#include <cstddef>
#include <cstdint>
extern "C" {
struct ggml_context; struct ggml_tensor; struct ggml_cgraph; struct gguf_context;
using Tensor=ggml_tensor*; using Ctx=ggml_context*;
struct ggml_init_params {size_t mem_size; void *mem_buffer; bool no_alloc;};
struct gguf_init_params {bool no_alloc; Ctx *ctx;};
gguf_context* gguf_init_from_file(const char*,gguf_init_params);
void gguf_free(gguf_context*); int64_t gguf_find_key(const gguf_context*,const char*);
size_t gguf_get_arr_n(const gguf_context*,int64_t);
const char* gguf_get_arr_str(const gguf_context*,int64_t,size_t);
uint32_t gguf_get_val_u32(const gguf_context*,int64_t);
Ctx ggml_init(ggml_init_params); void ggml_free(Ctx);
Tensor ggml_get_tensor(Ctx,const char*); void* ggml_get_data(Tensor);
Tensor ggml_new_tensor_1d(Ctx,int,int64_t); Tensor ggml_new_tensor_2d(Ctx,int,int64_t,int64_t);
Tensor ggml_add(Ctx,Tensor,Tensor); Tensor ggml_mul(Ctx,Tensor,Tensor);
Tensor ggml_mul_mat(Ctx,Tensor,Tensor); Tensor ggml_norm(Ctx,Tensor,float);
Tensor ggml_gelu(Ctx,Tensor); Tensor ggml_soft_max(Ctx,Tensor); Tensor ggml_scale(Ctx,Tensor,float);
Tensor ggml_get_rows(Ctx,Tensor,Tensor); Tensor ggml_concat(Ctx,Tensor,Tensor,int);
Tensor ggml_view_2d(Ctx,Tensor,int64_t,int64_t,size_t,size_t);
Tensor ggml_reshape_2d(Ctx,Tensor,int64_t,int64_t); Tensor ggml_reshape_3d(Ctx,Tensor,int64_t,int64_t,int64_t);
Tensor ggml_permute(Ctx,Tensor,int,int,int,int); Tensor ggml_cont(Ctx,Tensor);
ggml_cgraph* ggml_new_graph(Ctx); void ggml_build_forward_expand(ggml_cgraph*,Tensor);
struct lua_State;
const char* luaL_checklstring(lua_State*,int,size_t*);
void lua_pushnumber(lua_State*,double); void lua_pushnil(lua_State*);
const char* lua_pushstring(lua_State*,const char*);
}

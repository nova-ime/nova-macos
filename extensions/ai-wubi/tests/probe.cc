#include <chrono>
#include <cstdio>
#include <cstring>
#include <iostream>
#include <string>
#include <vector>
#include <algorithm>
#include <sys/resource.h>
#include <cstdlib>
struct rime_traits_t {
 int size; const char *shared,*user,*name,*code,*version,*app;
 const char **modules; int level; const char *log,*prebuilt,*staging;
};
struct rime_candidate_list_iterator_t {
 void *ptr; int index; struct {char *text,*comment; void *reserved;} candidate;
};
struct rime_commit_t {int size; char* text;};
void RimeSetup(rime_traits_t*); void RimeInitialize(rime_traits_t*);
unsigned long RimeCreateSession(); int RimeSelectSchema(unsigned long,const char*);
void RimeSetOption(unsigned long,const char*,int);
int RimeProcessKey(unsigned long,int,int); void RimeClearComposition(unsigned long);
int RimeCandidateListBegin(unsigned long,rime_candidate_list_iterator_t*);
int RimeCandidateListNext(rime_candidate_list_iterator_t*);
void RimeCandidateListEnd(rime_candidate_list_iterator_t*);
int RimeGetProperty(unsigned long,const char*,char*,size_t);
int RimeGetCommit(unsigned long,rime_commit_t*); void RimeFreeCommit(rime_commit_t*);
int RimeDestroySession(unsigned long); void RimeFinalize();
int main(int argc,char** argv){
 if(argc<4)return 2;
 const char* modules[]={"default","lua","nova_lm",nullptr};
 rime_traits_t t={sizeof(t)-sizeof(int),argv[1],argv[2],"probe","probe","1","rime.probe",modules,2,argv[2]};
 RimeSetup(&t); RimeInitialize(&t); auto id=RimeCreateSession();
 if(!RimeSelectSchema(id,"nova_ai_wubi"))return 3;
 if(std::getenv("WUBI_FIXED"))RimeSetOption(id,"wubi_auto_split",0);
 if(std::getenv("WUBI_NO_AI"))RimeSetOption(id,"wubi_ai",0);
 std::vector<double> times;
 for(int a=3;a<argc;a++){
  RimeClearComposition(id);
  for(unsigned char ch:std::string(argv[a])){
   auto begin=std::chrono::steady_clock::now();
   int k=ch=='~'?0xff09:ch=='^'?0xfe20:ch=='<'?0xff08:ch;
   const bool shifted=ch=='^' || (ch>='A' && ch<='Z');
   RimeProcessKey(id,k,shifted?1:0);
   times.push_back(std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-begin).count());
   rime_commit_t commit={sizeof(commit)-sizeof(int)};
   if(RimeGetCommit(id,&commit)){std::cout<<"COMMIT "<<commit.text<<"\n";RimeFreeCommit(&commit);}
  }
  char ranked[8]={}; RimeGetProperty(id,"wubi_ranked",ranked,sizeof ranked);
  std::cout<<"MODEL "<<ranked<<"\nCAND ";
  rime_candidate_list_iterator_t iter={};
  if(RimeCandidateListBegin(id,&iter)){
   int n=0;while(n++<5 && RimeCandidateListNext(&iter))std::cout<<iter.candidate.text<<" ";
   RimeCandidateListEnd(&iter);
  }
  std::cout<<std::endl;
  if(std::getenv("WUBI_TREE")){
   char tree[32768]={};RimeGetProperty(id,"nova_tree",tree,sizeof tree);
   std::cout<<"TREE_BEGIN\n"<<tree<<"\nTREE_END\n";
  }
 }
 if(!times.empty()){
  std::sort(times.begin(),times.end());struct rusage usage{};getrusage(RUSAGE_SELF,&usage);
  std::cout<<"keys="<<times.size()<<" p50_ms="<<times[times.size()/2]
    <<" p95_ms="<<times[(times.size()-1)*95/100]<<" max_ms="<<times.back()
    <<" peak_MiB="<<usage.ru_maxrss/1048576.0<<std::endl;
 }
 RimeDestroySession(id);RimeFinalize();
}

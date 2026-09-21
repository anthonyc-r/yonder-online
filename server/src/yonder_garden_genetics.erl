-module(yonder_garden_genetics).
-export([new/1,inherit/3,traits/1,colour/1,draw/2]).
loci()->[red,green,blue,size,resilience,bloom_quality].
draw(Seed,Tag)-><<N:32,_/binary>>=crypto:hash(sha256,term_to_binary({Seed,Tag},[deterministic])),N/4294967296.
new(Seed)->maps:from_list([{K,{allele(draw(Seed,{K,1})),allele(draw(Seed,{K,2}))}}||K<-loci()]).
allele(N) when N<0.25-> -1;allele(N) when N<0.75->0;allele(_)->1.
inherit(A,B,Seed)->maps:from_list([{K,{passed(maps:get(K,A),Seed,{K,1}),passed(maps:get(K,B),Seed,{K,2})}}||K<-loci()]).
passed(Pair,Seed,Tag)->V=element(1+trunc(draw(Seed,{Tag,pick})*2),Pair),
 case draw(Seed,{Tag,mutate})<0.01 of false->V;true->lists:nth(1+trunc(draw(Seed,{Tag,new})*2),lists:delete(V,[-1,0,1])) end.
value(G,K)->{A,B}=maps:get(K,G,{0,0}),(A+B)/2.
traits(G)->#{size=>1+0.2*value(G,size),resilience=>1+0.25*max(0,value(G,resilience)),bloom_quality=>10*value(G,bloom_quality)}.
colour(G)->{0.65+0.35*value(G,red),0.65+0.35*value(G,green),0.65+0.35*value(G,blue)}.

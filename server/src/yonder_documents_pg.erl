-module(yonder_documents_pg).
-export([read/4,apply/3]).
read(C,W,Id,Number)->
    {ok,_,Rows}=epgsql:equery(C,"SELECT p.payload FROM yonder_document_members m JOIN yonder_document_pages p USING(world_id,page_id) WHERE m.world_id=$1 AND m.document_id=$2 AND m.page_number=$3",[W,Id,Number]),
    case Rows of [{B}]->{ok,binary_to_term(B,[safe])};[]->
        {ok,_,Print}=epgsql:equery(C,"SELECT payload FROM yonder_print_source WHERE world_id=$1 AND press_id=$2 AND page_number=$3",[W,Id,Number]),
        case Print of [{B}]->{ok,binary_to_term(B,[safe])};[]->{ok,yonder_documents:blank(Id)} end end.
apply(C,W,Effects)->lists:foreach(fun
    ({save,Id,Old,Page})->
        B=term_to_binary(Page,[compressed,deterministic]),true=byte_size(B)=<65536,
        case Old of
            0->{ok,1}=epgsql:equery(C,"INSERT INTO yonder_document_pages VALUES($1,$2,$3,$4)",[W,Id,maps:get(revision,Page),B]),
                {ok,1}=epgsql:equery(C,"INSERT INTO yonder_document_members VALUES($1,$2,1,$2)",[W,Id]);
            _->{ok,1}=epgsql:equery(C,"UPDATE yonder_document_pages SET revision=$4,payload=$5 WHERE world_id=$1 AND page_id=$2 AND revision=$3",[W,Id,Old,maps:get(revision,Page),B]) end;
    ({start_print,Press,Source,N})->
        {ok,N}=epgsql:equery(C,"INSERT INTO yonder_print_source SELECT m.world_id,$3,m.page_number,p.payload FROM yonder_document_members m JOIN yonder_document_pages p USING(world_id,page_id) WHERE m.world_id=$1 AND m.document_id=$2",[W,Source,Press]);
    ({print_page,Id,Page})->
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_document_pages VALUES($1,$2,1,$3)",[W,Id,term_to_binary(Page,[compressed,deterministic])]);
    ({finish_print,Press,Id,Ids})->
        lists:foreach(fun({Page,N})->{ok,1}=epgsql:equery(C,"INSERT INTO yonder_document_members VALUES($1,$2,$3,$4)",[W,Id,N,Page]) end,lists:zip(Ids,lists:seq(1,length(Ids)))),
        {ok,_}=epgsql:equery(C,"DELETE FROM yonder_print_source WHERE world_id=$1 AND press_id=$2",[W,Press]);
    ({bind_page,Id,Source,N})->
        true=N>=1 andalso N=<100,
        {ok,1}=epgsql:equery(C,"INSERT INTO yonder_document_members SELECT world_id,$3,$4,page_id FROM yonder_document_members WHERE world_id=$1 AND document_id=$2 AND page_number=1",[W,Source,Id,N]);
    ({bind,Id,Ids})->
        true=length(Ids)>0 andalso length(Ids)=<100,
        lists:foreach(fun({Source,N})->
            {ok,1}=epgsql:equery(C,"INSERT INTO yonder_document_members SELECT world_id,$3,$4,page_id FROM yonder_document_members WHERE world_id=$1 AND document_id=$2 AND page_number=1",[W,Source,Id,N])
        end,lists:zip(Ids,lists:seq(1,length(Ids))))
end,Effects),ok.

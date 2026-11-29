-module(yonder_craft_test_support).
-export([complete/4]).

%% Existing content tests verify finished products. Reach that state through the
%% real Continue action instead of bypassing staged crafting or fabricating output.
complete(W,{ok,Plan},Now,Roll) when Roll=:=success;Roll=:=validate ->
    finish(W,Plan,Now,Roll,200);
complete(_W,Result,_Now,_Roll)->Result.

finish(_W,_Plan,_Now,_Roll,0)->error(crafting_did_not_finish);
finish(W,Plan,Now,Roll,Limit)->
    P=maps:get(player,Plan),
    case [I||#{type:=unfinished_craft}=I<-maps:get(inventory,P)] of
        []->{ok,Plan};
        [#{id:=Id,craft_project:=#{bundles:=[Bundle|_],recipe:=R}}|_]->
            [{Type,_}|_]=Bundle,
            Alternatives=maps:get(Type,maps:get(extra_alternatives,R,#{}),[]),
            Types=lists:usort([Type|Alternatives]++case Type of stick->[shaft];_->[] end),
            Inv=maps:get(inventory,P),
            [Material|_]=[I||I<-Inv,maps:get(type,I)=:=Type]++
                [I||I<-Inv,maps:get(type,I)=/=Type,lists:member(maps:get(type,I),Types)],
            {ok,Index}=yonder_player:item_index(P,maps:get(id,Material)),
            case yonder_expansion:plan(W,P#{selected=>Index},2160,{inv,Id},Now,fun()->error(continuation_allocated_id) end,Roll) of
                {ok,Next}->finish(W,Next,Now,Roll,Limit-1);
                Error->Error
            end
    end.

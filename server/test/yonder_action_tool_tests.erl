-module(yonder_action_tool_tests).
-include_lib("eunit/include/eunit.hrl").

player()->(yonder_player:new(<<"saved-tool">>))#{id=>1,
    inventory=>[yonder_item:new(11,shaft,80.0),yonder_item:new(12,mallet,80.0)],selected=>1}.

saved_item_preserves_visible_selection_and_economic_snapshot_test()->
    P=player(),
    Plan=yonder_action_tool:with(P,11,fun()->
        ?assertMatch({ok,#{id:=11}},yonder_player:selected_item(P)),
        ?assertEqual(11,yonder_water:selection(P)),
        {ok,#{id:=11},Next}=yonder_player:take_selected(P),
        yonder_economy:plan(P,Next,[])
    end),
    ?assertEqual(P,maps:get(before,Plan)),
    {ok,After}=yonder_economy:apply_player(P,Plan),
    ?assertMatch({ok,#{id:=12}},yonder_player:selected_item(After)),
    ?assertMatch({ok,#{id:=12}},yonder_player:selected_item(P)).

durable_payload_retains_current_activation_test()->
    P=player(),Expected=yonder_transfer_pg:player_payload(P),
    yonder_action_tool:with(P,11,fun()->
        ?assertEqual(Expected,yonder_transfer_pg:player_payload(P)),
        ?assertEqual(true,yonder_transfer_pg:player_matches(Expected,P)),
        ?assertMatch(#{selected:=12},binary_to_term(yonder_transfer_pg:player_payload(P),[safe]))
    end).

scope_restores_after_nested_call_and_exception_test()->
    P=player(),Other=P#{id=>2},
    ?assertThrow(failed,yonder_action_tool:with(P,11,fun()->
        ?assertMatch({ok,#{id:=12}},yonder_player:selected_item(Other)),
        yonder_action_tool:with(P,none,fun()->?assertEqual(none,yonder_player:selected_item(P)) end),
        ?assertMatch({ok,#{id:=11}},yonder_player:selected_item(P)),
        throw(failed)
    end)),
    ?assertEqual(current,yonder_action_tool:selection(P)),
    ?assertMatch({ok,#{id:=12}},yonder_player:selected_item(P)).

saved_water_and_inventory_tool_ignore_later_activation_test()->
    Water=yonder_item:new(14,water,80.0,0.5),
    Bowl=(yonder_item:new(13,wooden_bowl,80.0))#{contents=>[Water]},
    P=yonder_player:add_item(player(),Bowl),W=#{items=>#{}},
    yonder_action_tool:with(P,{water,{13,14}},fun()->
        ?assertEqual(none,yonder_player:selected_item(P)),
        ?assertMatch({ok,carried,#{id:=13},#{id:=14}},yonder_water:selected(W,P))
    end),
    Wet=P#{selected=>none,selected_water=>{13,14}},
    yonder_action_tool:with(Wet,11,fun()->
        ?assertEqual(none,yonder_water:selected(W,Wet)),
        ?assertMatch({ok,#{id:=11}},yonder_player:selected_item(Wet))
    end),
    ?assertNot(yonder_action_tool:available(W,P,99)).

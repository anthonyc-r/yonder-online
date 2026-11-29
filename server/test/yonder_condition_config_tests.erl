-module(yonder_condition_config_tests).
-include_lib("eunit/include/eunit.hrl").

batch_snapshot_and_cleanup_test() ->
    Old=application:get_env(yonder,condition_max_move_speed),
    try
        application:set_env(yonder,condition_max_move_speed,2.0),
        yonder_condition:with_config(fun()->
            ?assertEqual(2.0,yonder_condition:cfg(max_move_speed)),
            application:set_env(yonder,condition_max_move_speed,3.0),
            ?assertEqual(2.0,yonder_condition:cfg(max_move_speed)),
            yonder_condition:with_config(fun()->?assertEqual(3.0,yonder_condition:cfg(max_move_speed)) end),
            ?assertEqual(2.0,yonder_condition:cfg(max_move_speed))
        end),
        ?assertEqual(3.0,yonder_condition:cfg(max_move_speed)),
        ?assertThrow(abort,yonder_condition:with_config(fun()->throw(abort) end)),
        application:set_env(yonder,condition_max_move_speed,4.0),
        ?assertEqual(4.0,yonder_condition:cfg(max_move_speed)),
        application:set_env(yonder,condition_max_move_speed,7),
        yonder_condition:with_config(fun()->?assertEqual(7.0,yonder_condition:cfg(max_move_speed)) end),
        application:set_env(yonder,condition_max_move_speed,invalid),
        yonder_condition:with_config(fun()->?assertEqual(1.0,yonder_condition:cfg(max_move_speed)) end)
    after case Old of undefined->application:unset_env(yonder,condition_max_move_speed);
        {ok,V}->application:set_env(yonder,condition_max_move_speed,V) end end.

-module(yonder_physical_dormancy_tests).
-include_lib("eunit/include/eunit.hrl").
inactive_garrison_and_refuge_repair_do_not_touch_storage_test()->
    W= <<"dormant-world">>,Site=#{kind=>refuge,id=>9,parent=>0,x=>64,y=>64,guard_due=>1,due=>2},
    yonder_simulation_interest:with_scope(W,[],fun()->
        %% No connection is supplied: any physical read/write would fail.
        ?assertEqual(Site,yonder_civic_guard_pg:garrison(no_connection,W,Site,999999,true)),
        ?assertEqual(ok,yonder_civic_refuge_pg:tick(no_connection,W,Site,999999))
    end).

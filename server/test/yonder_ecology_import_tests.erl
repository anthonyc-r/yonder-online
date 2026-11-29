-module(yonder_ecology_import_tests).
-include_lib("eunit/include/eunit.hrl").

page(Capacity)->#{trees=>yonder_ecology_trees:new(),tree_borders=><<0:4096>>,
    tree_capacity=>Capacity,natural_trees=>0}.

batch_preserves_tree_clocks_and_borders_test()->
    Now=30000000,Juvenile=Now+172800,Blocked=16#ffffffff,
    %% Adjacent imported chunks and a boundary-only recipient must merge into
    %% one update per page, including when another source already edited it.
    Pages=#{{0,0}=>page(3),{1,0}=>page(2),{0,1}=>page(0)},
    Trees=[{1,0,0,31,true,1},{2,0,0,1023,true,Blocked},
        {3,1,0,0,true,Juvenile},{4,1,0,10,false,Blocked}],
    Updates=yonder_ecology_pg:import_tree_pages(Trees,Pages,Now),
    ?assertEqual(3,length(Updates)),
    [{0,0,A,AB,2,AM},{0,1,C,CB,0,CM},{1,0,B,BB,1,BM}]=Updates,
    ?assertEqual({1,Now},yonder_ecology_trees:cell(A,31)),
    ?assertEqual({Blocked,0},yonder_ecology_trees:cell(A,1023)),
    ?assertEqual({Juvenile,0},yonder_ecology_trees:cell(B,0)),
    ?assertEqual({Blocked,0},yonder_ecology_trees:cell(B,10)),
    ?assertEqual(yonder_ecology_trees:new(),C),
    ?assertEqual(<<Juvenile:32/little>>,binary:part(AB,32*4,4)),
    ?assertEqual(<<1:32/little>>,binary:part(BB,96*4,4)),
    ?assertEqual(<<Blocked:32/little>>,binary:part(BB,127*4,4)),
    ?assertEqual(<<Blocked:32/little>>,binary:part(CB,31*4,4)),
    ?assertEqual(yonder_ecology:candidates([30,31,63,991,1022,1023]),AM),
    ?assertEqual(yonder_ecology:candidates([31]),CM),
    ?assertEqual(yonder_ecology:candidates([0,1,9,10,11,32,42,992]),BM).

existing_batch_data_and_capacity_test()->
    Now=30000000,
    Existing=(page(2))#{trees=>yonder_ecology_trees:put(yonder_ecology_trees:new(),100,1,Now-1),
        tree_borders=><<123:32/little,0:4064>>,natural_trees=>1},
    [{0,0,Summary,Borders,1,_}]=yonder_ecology_pg:import_tree_pages([{1,0,0,110,true,1}],#{{0,0}=>Existing},Now),
    ?assertEqual({1,Now-1},yonder_ecology_trees:cell(Summary,100)),
    ?assertEqual({1,Now},yonder_ecology_trees:cell(Summary,110)),
    ?assertEqual(maps:get(tree_borders,Existing),Borders),
    ?assertThrow(object_density_budget,yonder_ecology_pg:import_tree_pages(
        [{1,0,0,110,true,1},{2,0,0,111,true,1}],#{{0,0}=>Existing},Now)),
    ?assertThrow(ecology_import_occupied,yonder_ecology_pg:import_tree_pages(
        [{1,0,0,100,true,1}],#{{0,0}=>Existing},Now)),
    ?assertThrow(ecology_import_occupied,yonder_ecology_pg:import_tree_pages(
        [{1,0,0,110,true,1},{2,0,0,110,false,1}],#{{0,0}=>Existing},Now)).

maturity_semantics_test()->
    ?assertEqual(1,yonder_ecology_pg:tree_maturity(#{type=>0,stage=>3,planted_ms=>0})),
    ?assertEqual(200000+172800,yonder_ecology_pg:tree_maturity(#{type=>1,stage=>0,planted_ms=>200000*60000})),
    ?assertEqual(16#ffffffff,yonder_ecology_pg:tree_maturity(#{type=>4,stage=>3})),
    ?assertEqual(16#ffffffff,yonder_ecology_pg:tree_maturity(#{type=>0,stage=>4})).

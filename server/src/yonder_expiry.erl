-module(yonder_expiry).
-export([new/1, replace/4, due/3]).
new(Values) ->
    Table = ets:new(?MODULE,[ordered_set]),
    maps:foreach(fun(Key, Until) -> ets:insert(Table,{{Until,Key}}) end, Values),
    Table.
replace(Table, Key, Old, New) ->
    ets:delete(Table,{Old,Key}),
    ets:insert(Table,{{New,Key}}), ok.
due(Table, Now, Budget) -> due(Table, Now, Budget, []).
due(_, _, 0, Acc) -> lists:reverse(Acc);
due(Table, Now, Budget, Acc) ->
    case ets:first(Table) of
        {Until,Key} = Entry when Until =< Now ->
            ets:delete(Table,Entry), due(Table,Now,Budget-1,[Key|Acc]);
        _ -> lists:reverse(Acc)
    end.

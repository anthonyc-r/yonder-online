-module(yonder_sup).
-behaviour(supervisor).

-export([start_link/0, init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    World = #{
        id => yonder_world,
        start => {yonder_world, start_link, []},
        restart => permanent,
        shutdown => 5000,
        type => worker,
        modules => [yonder_world]
    },
    {ok, {#{strategy => one_for_one, intensity => 5, period => 10}, [World]}}.

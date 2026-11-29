-module(yonder_sup).
-behaviour(supervisor).

-export([start_link/0, init/1]).

start_link() ->
    supervisor:start_link({local, ?MODULE}, ?MODULE, []).

init([]) ->
    Storage = [#{id=>yonder_db_pool,start=>{yonder_db_pool,start_link,
        [yonder_db_config:options()]},shutdown=>5000}],
    World = #{
        id => yonder_world,
        start => {yonder_world, start_link, []},
        restart => permanent,
        shutdown => 5000,
        type => worker,
        modules => [yonder_world]
    },
    {ok, {#{strategy => rest_for_one, intensity => 5, period => 10}, [#{id => yonder_metrics, start => {yonder_metrics, start_link, []}}] ++ Storage ++
        [#{id=>yonder_read_cache,start=>{yonder_read_cache,start_link,[]}},
         #{id => yonder_outbox, start => {yonder_outbox, start_link, []}},
         #{id=>yonder_router,start=>{yonder_router,start_link,[]}},
         #{id=>yonder_environment_cache,start=>{yonder_environment_cache,start_link,[]}},
         #{id=>yonder_ecology_cache,start=>{yonder_ecology_cache,start_link,[]}},
         #{id=>yonder_trade,start=>{yonder_trade,start_link,[]}},
         #{id=>yonder_rappel_usage,start=>{yonder_rappel_usage,start_link,[]}},
         #{id=>yonder_region_sup,start=>{yonder_region_sup,start_link,[]},type=>supervisor,shutdown=>infinity},World,#{id=>yonder_ecology_jobs,start=>{yonder_ecology_jobs,start_link,[]}},#{id=>yonder_civic_service,start=>{yonder_civic_service,start_link,[]}},#{id=>yonder_animal_jobs,start=>{yonder_animal_jobs,start_link,[]}},#{id=>yonder_expansion_jobs,start=>{yonder_expansion_jobs,start_link,[]}},#{id=>yonder_maintenance,start=>{yonder_maintenance,start_link,[]}}]}}.

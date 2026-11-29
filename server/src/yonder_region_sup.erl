-module(yonder_region_sup).
-behaviour(supervisor).
-export([start_link/0,init/1,start_region/1,stop_region/1]).
start_link()->supervisor:start_link({local,?MODULE},?MODULE,[]).
init([])->{ok,{#{strategy=>one_for_one,intensity=>20,period=>10},[]}}.
start_region(Region)->supervisor:start_child(?MODULE,#{id=>Region,
    start=>{yonder_world,start_region,[Region]},restart=>permanent,shutdown=>5000}).
stop_region(Region)->supervisor:terminate_child(?MODULE,Region),supervisor:delete_child(?MODULE,Region).

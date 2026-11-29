-module(yonder_db_config).
-export([options/0,connection/0]).

%% Share libpq environment names with the explicit administration commands.
%% Explicit application configuration wins, including isolated test services.
options() ->
    Config=application:get_env(yonder,postgres,#{}),
    Config#{connection=>maps:merge(connection(),maps:get(connection,Config,#{}))}.
connection() ->
    #{host=>os:getenv("PGHOST","127.0.0.1"),
      port=>list_to_integer(os:getenv("PGPORT","5432")),
      username=>os:getenv("PGUSER",os:getenv("USER","yonder")),
      database=>os:getenv("PGDATABASE","yonder"),
      password=>os:getenv("PGPASSWORD","")}.

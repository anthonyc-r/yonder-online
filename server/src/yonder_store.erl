-module(yonder_store).
-export([load_map/0,load_or_new_player/2,get_account/1,register_account/3,load_player/1,save_player/1,commit_transfer/1,commit_economy/1,commit_ground_decay/2,load_world/0,load_buried/0,next_item_id/0,peek_item_id/0,load_forage_until/0,expire_forage/2]).

%% PostgreSQL is the sole durable backend. Administrative mutations use the
%% explicit world tools; gameplay uses revisioned transaction plans.
load_map() -> yonder_store_pg:load_map().
load_or_new_player(A0,A1) -> yonder_store_pg:load_or_new_player(A0,A1).
get_account(A0) -> yonder_store_pg:get_account(A0).
register_account(A0,A1,A2) -> yonder_store_pg:register_account(A0,A1,A2).
load_player(A0) -> yonder_store_pg:load_player(A0).
save_player(A0) -> yonder_store_pg:save_player(A0).
commit_transfer(A0) -> yonder_store_pg:commit_transfer(A0).
commit_economy(A0) -> yonder_store_pg:commit_economy(A0).
commit_ground_decay(A0,A1) -> yonder_store_pg:commit_ground_decay(A0,A1).
load_world() -> yonder_store_pg:load_world().
load_buried() -> yonder_store_pg:load_buried().
next_item_id() -> yonder_store_pg:next_item_id().
peek_item_id() -> yonder_store_pg:peek_item_id().
load_forage_until() -> yonder_store_pg:load_forage_until().
expire_forage(A0,A1) -> yonder_store_pg:expire_forage(A0,A1).

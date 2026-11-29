-module(yonder_grazing).
-export([percent/1,supply/1,pasture/3]).
-export([events/6]).
events(_,_,_,_,_,[])->ok;
events(C,W,Cx,Cy,Old,Edits)->
    Changed=[{Cx*32+I rem 32,Cy*32+I div 32,percent(yonder_ecology:surface_cell(Cell))}
        ||{I,Cell}<-Edits,percent(yonder_ecology:surface_cell(Cell))=/=percent(yonder_ecology:surface_cell(yonder_ecology:cell(Old,I)))],
    case Changed of []->ok;_->
        {ok,_}=epgsql:equery(C,"INSERT INTO yonder_animal_environment_events(world_id,tile_x,tile_y,at_ms,grazing,grazing_percent)"
            " SELECT $1,t.x,t.y,$5,t.p>0,t.p FROM unnest($2::integer[],$3::integer[],$4::smallint[]) t(x,y,p)"
            " WHERE EXISTS(SELECT 1 FROM yonder_animals a WHERE a.world_id=$1 AND a.region_x=t.x/256 AND a.region_y=t.y/256 AND a.tile_x=t.x AND a.tile_y=t.y)"
            " ON CONFLICT(world_id,tile_x,tile_y,at_ms) DO UPDATE SET grazing=EXCLUDED.grazing,grazing_percent=EXCLUDED.grazing_percent",
            [W,[X||{X,_,_}<-Changed],[Y||{_,Y,_}<-Changed],[P||{_,_,P}<-Changed],erlang:system_time(millisecond)]),ok end.
percent(Surface) when is_integer(Surface)->case Surface band 128 of
    128->0;_->case Surface band 31 of 0->100;8->100;9->50;19->50;20->25;21->100;_->0 end end;
percent(tundra)->50;percent(desert)->25;percent(rainforest)->100;percent(grass)->100;percent(wildflower_meadow)->100;percent(heather_moor)->50;percent(_)->0.
supply(#{animal:=A})->case maps:get(grazing,A,false) of
    true->maps:get(grazing_percent,A,100)/100;false->0.0 end.
pasture(I,true,At)->pasture(I,100,At);
pasture(I,false,At)->pasture(I,0,At);
pasture(#{animal:=A}=I,Percent,At)->
    Rate=case lists:member(maps:get(type,I),[rabbit,deer,horse,reindeer,camel,tapir]) of true->Percent;false->0 end,
    Previous=round(supply(I)*100),
    Until=case Previous>Rate of
        true->max(maps:get(fed_until,A),At+round(yonder_animal:cfg(fullness_ms)*yonder_animal:food_multiplier(I)*Previous/100));
        false->maps:get(fed_until,A) end,
    I#{animal=>A#{grazing=>Rate>0,grazing_percent=>Rate,fed_until=>Until}}.

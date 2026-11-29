"""Boot a fresh VM against saved animals, without warming schema atoms in setup."""
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest

from isolated_pg import IsolatedPostgres

SCRIPTS = Path(__file__).resolve().parent
PREAMBLE = '''#!/usr/bin/env escript
%%! +S 2:2
-mode(compile).
main([Root,Dir])->
    [code:add_patha(P)||P<-filelib:wildcard(filename:join(Root,"_build/default/lib/*/ebin"))],
    ok=application:load(yonder),
'''
SEED = '''
    {ok,fixture_pg,Code}=compile:file(filename:join(Root,"scripts/fixture_pg.erl"),[binary,report_errors]),
    {module,fixture_pg}=code:load_binary(fixture_pg,"fixture_pg.erl",Code),
    ok=fixture_pg:prepare(filename:join(Dir,"fixture.ymap")),
    {C,W}=get(fixture_pg),Now=erlang:system_time(millisecond),
    Terrain=maps:from_list([{{X,Y},{80,grass,20}}||X<-lists:seq(0,64),Y<-lists:seq(0,64)]),
    View=#{width=>64,height=>64,corners=>Terrain,walls=>#{},expansion_walls=>#{},items=>#{},items_by_chunk=>#{}},
    [begin
        Id=fixture_pg:allocate(animal),I=yonder_animal:new(Id,S,{10.5,10.5},Now,Id),
        {move,I,Moved}=yonder_animal_sim:step(View,I,[#{id=>1,x=>13.5,y=>10.5,mine_cell=>0}],Now),
        %% Older worlds retain the pre-pursuit threat field. Seed it in this
        %% VM so the fresh boot must supply its own compatibility vocabulary.
        Saved=Moved#{animal=>(maps:get(animal,Moved))#{threat=>{{13.5,10.5},Now}}},
        {ok,_,committed}=yonder_pg:execute(C,{mutate,W,Id,yonder_commands:uuid(crypto:strong_rand_bytes(16)),1,
            crypto:hash(sha256,term_to_binary(Saved)),[{Id,0,0}],[{put,yonder_animal_pg:row(Saved)}],<<>>})
    end||S<-yonder_animal:species()],
    fixture_pg:close(),io:format("PASS saved animals~n").
'''
BOOT = '''
    _=Dir,
    application:set_env(yonder,port,0),application:set_env(yonder,world_name,<<"fixture">>),
    application:set_env(yonder,animals,#{spawn_budget=>0}),
    {ok,_}=application:ensure_all_started(yonder),
    true=is_integer(ranch:get_port(yonder_tcp)),
    Context=maps:get(context,yonder_router:boot()),
    {ok,Bundle}=yonder_db_pool:request({object_bundle,maps:get(world,Context),maps:get(generation,Context),0,0}),
    6=length([I||{item,I}<-maps:get(surface,Bundle),maps:get(id,I) bsr 56=:=5]),
    %% Unknown persisted atoms must still be rejected by safe decoding.
    Name = <<"unknown_saved_atom_cold_start_regression_749120">>,
    Bad = <<131,119,(byte_size(Name)),Name/binary>>,
    rejected=try binary_to_term(Bad,[safe]),accepted catch error:badarg->rejected end,
    ok=application:stop(yonder),io:format("PASS cold start with saved animals~n").
'''


class ColdStart(unittest.TestCase):
    def test_saved_animals_in_fresh_vm(self):
        with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix="yonder-cold-start-") as directory:
            folder = Path(directory)
            count = 65 * 65
            (folder / "fixture.ymap").write_bytes(
                struct.pack("<4sHHHfffI", b"YMAP", 2, 64, 64, 10.5, 10.5, 0, 1)
                + struct.pack("<II", 1, count * 5) + struct.pack("<hBh", 80, 0, 20) * count
            )
            for phase, source in [("seed", SEED), ("boot", BOOT)]:
                script = folder / f"{phase}.escript"
                script.write_text(PREAMBLE + source)
                result = subprocess.run(["escript", str(script), str(SCRIPTS.parent), directory],
                                        env=db.env, capture_output=True, text=True, timeout=60)
                output = result.stdout + result.stderr
                (db.root / f"{phase}.log").write_text(output)
                self.assertEqual(result.returncode, 0, output[-8000:])
                self.assertIn("PASS", output)


if __name__ == "__main__":
    unittest.main()

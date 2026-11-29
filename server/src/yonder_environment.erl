-module(yonder_environment).
-export([empty/0,cell/2,advance/5,advance/6,advance_step/6,break/2,capacity/1,holds/3,thick/1,moisture/4]).
%% Four bytes/tile: snow and ice in tenths of a millimetre. Never terrain height.
%% A separate 16-bit reservoir records liquid input minus evaporation; 32768 is
%% neutral relative to the world's original ecological baseline.
empty()-><<0:32768>>.
cell(B,I)-><<S:16/little,H:16/little>>=binary:part(B,I*4,4),#{snow=>S/10.0,ice=>H/10.0}.
capacity(Mm)->5.0*math:pow(Mm/10.0,2).
holds(Mm,Kg,Roll)->Mm>=20 andalso Kg<capacity(Mm)*(0.9+0.2*Roll).
thick(Mm)->Mm>=120.
break(B,I)-><<A:(I*4)/binary,S:16/little,_:16,T/binary>>=B,<<A/binary,S:16/little,0:16,T/binary>>.
moisture(Wet,I,Baseline,Drainage)->
    <<V:16/little>>=binary:part(Wet,I*2,2),
    Offset=(V-32768)/32768,
    Delta=case Offset>=0 of true->Offset*(255-Baseline)*(1-Drainage/255);false->Offset*51 end,
    max(0,min(255,round(Baseline+Delta))).
advance(B,From,Now,C,Env)->
    {Next,_}=advance(B,binary:copy(<<32768:16/little>>,1024),From,Now,C,Env),Next.
%% Historical forcing is sampled once per hour. The reconstruction horizon is
%% bounded to one 48-real-day year, independent of server downtime.
advance(B,Wet,From,Now,C,#{x:=X,y:=Y,heights:=Heights,salt:=Salt})->
    Start=max(From,Now-48*86400000),
    integrate(B,Wet,Start,max(Start,Now),C,X,Y,Heights,Salt).
%% Cold pages may need the entire reconstruction horizon. Commit bounded
%% portions so a worker timeout cannot discard and repeat all 48 days forever.
%% The caller must keep partial snapshots private until At reaches Now.
advance_step(B,Wet,From,Now,C,Env)->
    Goal=max(From,Now),Start=max(From,Goal-48*86400000),At=min(Goal,Start+3*86400000),
    {Next,Water}=advance(B,Wet,Start,At,C,Env),{Next,Water,At}.
integrate(B,Wet,At,Now,_,_,_,_,_) when At>=Now->{B,Wet};
integrate(B,Wet,At,Now,C,X,Y,Heights,Salt)->
    Hour=At div 3600000*3600000,End=min(Now,Hour+3600000),
    A=(At-Hour)/60000,Bt=(End-Hour)/60000,
    Clim=yonder_climate:at(C,Hour+1800000),
    Rows=list_to_tuple([begin
        W=yonder_climate:sample(Clim,X*32+16,Y*32+J+0.5),
        {yonder_climate:ambient_temperature(Clim,X*32+16,Y*32+J+0.5),maps:get(snow,W)+maps:get(rain,W)}
    end||J<-lists:seq(0,31)]),
    {Surface,Water}=lists:unzip([begin
        <<S:16/little,H:16/little>>=binary:part(B,I*4,4),
        <<Z:32/little-signed>>=binary:part(Heights,I*4,4),
        <<Liquid:16/little>>=binary:part(Wet,I*2,2),
        {Air,Precip}=element(I div 32+1,Rows),
        Temp=Air-max(0.0,Z*0.1)*0.015,
        Freeze=case binary:at(Salt,I) of 3->20;_->25 end,
        SnowFraction=yonder_climate:snow_fraction(Temp),
        Snow=bounded(S+increment(Precip*SnowFraction*2.0-max(0.0,Temp-25)*0.2,A,Bt),10000),
        Ice=case Z<0 of
            true->bounded(H+increment(max(0.0,Freeze-Temp)*0.12-max(0.0,Temp-Freeze)*0.3,A,Bt),10000);
            false->0 end,
        %% Snow contributes liquid only when it melts. Heat accelerates drying;
        %% this reservoir changes soil/vegetation moisture, never water height.
        Melt=max(0,S-Snow),
        Evaporation=0.4+max(0.0,Temp-35)/30,
        Moisture=bounded(Liquid+increment(Precip*(1-SnowFraction)*16-Evaporation,A,Bt)+Melt*8,65535),
        {<<Snow:16/little,Ice:16/little>>,<<Moisture:16/little>>}
    end||I<-lists:seq(0,1023)]),
    integrate(iolist_to_binary(Surface),iolist_to_binary(Water),End,Now,C,X,Y,Heights,Salt).
%% Any partition of an hour gives the same fixed-point surface increments.
increment(Rate,A,B)->round(Rate*B)-round(Rate*A).
bounded(N,Max)->max(0,min(Max,round(N))).

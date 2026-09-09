#include <OgreUnifiedShader.h>

OGRE_UNIFORMS(
    uniform vec4 cameraPosition;
    uniform vec4 lightPos;
    uniform vec4 lightDiffuse;
    uniform vec4 ambient;
    uniform vec4 fogColour;
    uniform vec4 fogParams;
    uniform vec4 skyUp;
    uniform vec4 skyDown;
    uniform vec4 surfaceDiffuse;
    uniform float shadowStrength;
    uniform float roughness;
    uniform float mineLight;
    uniform vec4 mineLampPosition;
    uniform vec4 mineLampColour;
    uniform float mineFloorHeight;
    uniform float mineSurfaceHeight;
    uniform float mineSkyExposure;
    uniform float mineTimber;
)

SAMPLER2D(tex, 0);
SAMPLER2D(shadowMap, 1);

#include "shadow.inc"
#include "lighting.inc"

MAIN_PARAMETERS
IN(vec3 oWorldPos, TEXCOORD0)
IN(vec3 oNormal, TEXCOORD1)
IN(vec2 oUv, TEXCOORD2)
IN(vec4 oShadowPos, TEXCOORD3)
MAIN_DECLARATION
{
    vec3 stone = texture2D(tex, oUv).rgb;
    vec3 grain = texture2D(tex, oUv * 3.17 + vec2(0.31, 0.73)).rgb;
    if(mineTimber>0.5) {
        // Long, uneven grain keeps support posts from reading as flat boxes.
        float across=abs(oNormal.x)>abs(oNormal.z)?oWorldPos.z:oWorldPos.x;
        if(abs(oNormal.y)>0.707)across=oWorldPos.z;
        float fibres=sin(across*115.0+sin(oWorldPos.y*1.8)*2.2+grain.r*3.0);
        stone=vec3(0.30,0.19,0.105)*(0.72+0.18*fibres+grain.r*.3);
    }
    float damp = 1.0 - smoothstep(0.0, 2.3, oWorldPos.y - mineFloorHeight);
    vec3 albedo = stone * mix(vec3(0.63, 0.68, 0.65), vec3(0.48, 0.55, 0.51), damp);
    albedo *= mix(vec3(0.65), vec3(1.15), grain) * mix(surfaceDiffuse.rgb,vec3(1.0),mineTimber);

    // Texture relief follows the dominant UV projection on floors AND walls.
    vec3 n = normalize(oNormal);
    vec3 V = cameraPosition.xyz - oWorldPos;
    if(dot(n,V)<0.0)n=-n;
    const vec3 luma=vec3(0.299,0.587,0.114);
    float h=dot(stone,luma);
    float hx=dot(texture2D(tex,oUv+vec2(0.004,0.0)).rgb,luma)-h;
    float hy=dot(texture2D(tex,oUv+vec2(0.0,0.004)).rgb,luma)-h;
    vec3 T=abs(n.x)>abs(n.z)?vec3(0,0,1):vec3(1,0,0);
    vec3 B=abs(n.y)>0.707?vec3(0,0,1):vec3(0,-1,0);
    n=normalize(n-(T-n*dot(n,T))*hx*5.0-(B-n*dot(n,B))*hy*5.0);

    vec3 lamp=mineLampPosition.xyz-oWorldPos;
    float distance2=dot(lamp,lamp);
    float attenuation=1.0/(1.0+0.10*distance2);
    float ndl=max(dot(n,normalize(lamp+vec3(0,0.0001,0))),0.0);
    float crevice=smoothstep(0.06,0.65,h);
    vec3 col=albedo*vec3(0.002,0.003,0.0035);
    vec3 direct=albedo*(0.10+0.90*ndl)*(0.45+0.55*crevice);
    // Restrained wet glints appear only around a real light, never as sky fill.
    vec3 halfway=normalize(normalize(lamp+vec3(0,0.0001,0))+normalize(V));
    float spec=pow(max(dot(n,halfway),0.0),32.0)*mix(0.015,0.065,damp)*ndl;
    col+=(direct+vec3(spec))*mineLampColour.rgb*max(mineLight-0.003,0.0)*attenuation*2.4;

    // Entrance tiles have no roof: the sky remains visible below the old
    // surface. Reduce its solid angle gradually with depth in the 4m cut.
    float skyDepth=max(mineSurfaceHeight-oWorldPos.y,0.0);
    float sky=mineSkyExposure/(1.0+skyDepth*skyDepth/16.0);
    vec3 outside=yonderLight(stone*mix(surfaceDiffuse.rgb,vec3(1.0),mineTimber),n,V,lightPos.xyz,lightDiffuse.rgb,
        ambient.rgb,skyUp.rgb,skyDown.rgb,0.9,sampleFocusedShadow(oShadowPos));
    outside=yonderFog(outside,fogColour.rgb,fogParams,length(V),oWorldPos,cameraPosition.xyz);
    col+=outside*sky;
    gl_FragColor = vec4(col, 1.0);
}

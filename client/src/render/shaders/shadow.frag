#version 450
layout(location=2) in vec2 texCoord;
layout(location=3) in vec4 tint;
layout(set=1,binding=0) uniform sampler2D albedo;
void main(){if(texture(albedo,texCoord).a*tint.a<.35)discard;}

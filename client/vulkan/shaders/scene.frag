#version 450
layout(location=0) in vec3 litColor;
layout(location=1) in float distanceToCamera;
layout(location=0) out vec4 outColor;
void main() {
    float fog=1-exp(-distanceToCamera*.0013);
    outColor=vec4(mix(litColor,vec3(.47,.65,.77),fog),1);
}

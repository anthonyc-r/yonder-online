#version 450
layout(location=0) in vec3 position;
layout(location=1) in vec3 normal;
layout(location=2) in vec3 color;
layout(location=3) in vec4 offsetScale;
layout(location=4) in vec4 tintPage;
layout(set=0,binding=0,std430) readonly buffer Heights { float heights[]; };
layout(push_constant) uniform Camera { mat4 viewProjection; } camera;
layout(location=0) out vec3 litColor;
layout(location=1) out float distanceToCamera;
float sampleHeight(ivec2 p) {
    p=clamp(p,ivec2(0),ivec2(32));
    return heights[int(tintPage.w)*1089+p.y*33+p.x];
}
void main() {
    vec3 p=position, n=normal;
    if(tintPage.w>=0) {
        ivec2 cell=ivec2(round(p.xz/4));
        p.y=sampleHeight(cell);
        int dx=min(cell.x+1,32)-max(cell.x-1,0);
        int dz=min(cell.y+1,32)-max(cell.y-1,0);
        n=normalize(vec3((sampleHeight(cell-ivec2(1,0))-sampleHeight(cell+ivec2(1,0)))/(4*dx),
            1,(sampleHeight(cell-ivec2(0,1))-sampleHeight(cell+ivec2(0,1)))/(4*dz)));
    }
    p=p*offsetScale.w+offsetScale.xyz;
    litColor=color*tintPage.rgb*(.32+.85*max(dot(n,normalize(vec3(.4,.8,.3))),0));
    distanceToCamera=length(p);
    gl_Position=camera.viewProjection*vec4(p,1);
}

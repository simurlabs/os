#version 440
// Simurvan moving wallpaper (ADR 0355): Abrisham (the Night theme). params.y ribbons (1-6), params.z glow.
// Ported from the approved prototype (GLSL ES 1.00) to GLSL 440 for qsb.
// Every motion is a function of time / period, so the loop is seamless.
// Built to abrisham-silk.frag.qsb at package time (packaging/stage.sh).
layout(location = 0) in vec2 qt_TexCoord0;
layout(location = 0) out vec4 fragColor;
layout(std140, binding = 0) uniform buf {
    mat4 qt_Matrix;
    float qt_Opacity;
    vec2 res;      // render size in pixels (the layer's, below the screen's)
    float time;    // seconds since the intro began (speed applied by the shell)
    float intro;   // 0 -> 1 over the intro
    float period;  // loop period, seconds
    vec4 params;   // y, z: the shader's own parameters (theme.json)
    vec4 base;
    vec4 deep;
    vec4 accent;
    vec4 accent2;
    vec4 glow;
    vec4 ember;
};
#define TAU 6.28318530718
#define PI  3.14159265359
float hash12(vec2 p){ vec3 p3=fract(vec3(p.xyx)*.1031); p3+=dot(p3,p3.yzx+33.33); return fract((p3.x+p3.y)*p3.z); }
vec2 hash22(vec2 p){ vec3 p3=fract(vec3(p.xyx)*vec3(.1031,.1030,.0973)); p3+=dot(p3,p3.yzx+33.33); return fract((p3.xx+p3.yz)*p3.zy); }
float gnoise(vec2 p){
  vec2 i=floor(p), f=fract(p); vec2 u=f*f*f*(f*(f*6.-15.)+10.);
  float a=dot(hash22(i)*2.-1., f);
  float b=dot(hash22(i+vec2(1.,0.))*2.-1., f-vec2(1.,0.));
  float c=dot(hash22(i+vec2(0.,1.))*2.-1., f-vec2(0.,1.));
  float d=dot(hash22(i+vec2(1.,1.))*2.-1., f-vec2(1.,1.));
  return mix(mix(a,b,u.x),mix(c,d,u.x),u.y);
}
float fbm(vec2 p){ float s=0., a=.5; mat2 m=mat2(1.6,1.2,-1.2,1.6); for(int i=0;i<4;i++){ s+=a*gnoise(p); p=m*p; a*=.5; } return s; }
float easeOut(float x){ x=clamp(x,0.,1.); return 1.-pow(1.-x,3.); }
// Triangular dither, +-1 LSB: no banding in slow 8-bit gradients.
vec3 dither(vec3 c, vec2 fc){ float n=hash12(fc)+hash12(fc+vec2(17.31,4.7))-1.; return c+n/255.; }

void main(){
  vec2 fc=vec2(qt_TexCoord0.x,1.-qt_TexCoord0.y)*res; vec2 uv=(fc-.5*res)/res.y;
  float ph=TAU*time/period;
  float it=easeOut(intro);
  vec3 col=mix(base.rgb,deep.rgb,smoothstep(.6,-.5,uv.y)*.6);
  float aspect=res.x/res.y;
  float x0=mix(-.62*aspect,.62*aspect+.4,smoothstep(0.,1.,intro));
  float unfurl=1.-smoothstep(x0-.35,x0,uv.x);
  vec3 light=vec3(0.);
  int n=int(clamp(params.y,1.,6.)+.5);
  for(int i=0;i<6;i++){
    if(i>=n) break;
    float fi=float(i);
    int ci=i-4*(i/4);
    vec3 c=ci==0?accent.rgb:(ci==1?glow.rgb:(ci==2?accent2.rgb:ember.rgb));
    float off=-.035+(fi-.5*float(n-1))*.33/max(float(n-1),1.); // four ribbons: -.20 + .11 i, as approved
    float y=off+.085*sin(1.3*uv.x+fi*1.7+ph*(i==1?2.:1.))
               +.040*sin(2.9*uv.x-fi*.9-ph*(i==2?2.:1.))
               +.018*sin(5.3*uv.x+fi*2.3+ph*3.);
    float d=uv.y-y;
    float wdt=.012+.008*sin(1.7*uv.x+ph+fi);
    float core=exp(-d*d/(wdt*wdt));
    float up=exp(-max(d,0.)/.22)*smoothstep(-.01,.03,d);   // aurora rising above the ribbon
    float fold=.62+.38*sin(9.*uv.x-1.5*d*30.+fi*2.+ph*2.);   // silk fold sheen
    float streak=.6+.4*gnoise(vec2(uv.x*7.+cos(ph)*.6+fi*5.,sin(ph)*.6));
    float edge=exp(-d*d/(wdt*wdt*.12));
    float halo=exp(-d*d/(.006));
    float gl=.5+params.z;
    light+=c*(core*fold*.34+edge*.22+(halo*.05+up*streak*.075)*gl);
  }
  col+=light*unfurl*(1.+.25*sin(PI*clamp(intro,0.,1.)));
  col*=1.-.16*dot(uv*.9,uv*.9);
  fragColor=vec4(dither(col,fc),1.)*qt_Opacity;
}

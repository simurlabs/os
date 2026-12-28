#version 440
// Simurvan moving wallpaper (ADR 0355): Chini (the Porcelain theme). params.y sheen, params.z breathe.
// Ported from the approved prototype (GLSL ES 1.00) to GLSL 440 for qsb.
// Every motion is a function of time / period, so the loop is seamless.
// Built to chini-tiles.frag.qsb at package time (packaging/stage.sh).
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
float box(vec2 p,float r){ vec2 d=abs(p)-r; return length(max(d,0.))+min(max(d.x,d.y),0.); }
mat2 rot(float a){ float c=cos(a),s=sin(a); return mat2(c,-s,s,c); }
float star8(vec2 p,float r){ return min(box(p,r),box(rot(PI/4.)*p,r)); }
void main(){
  vec2 fc=vec2(qt_TexCoord0.x,1.-qt_TexCoord0.y)*res; vec2 uv=(fc-.5*res)/res.y;
  float ph=fract(time/period);
  float it=easeOut(intro);
  float scale=4.2*(1.+.06*(1.-it));
  vec2 p=uv*scale; vec2 f=fract(p)-.5;
  float px=scale/res.y*1.2;
  float breath=(.5-.5*cos(TAU*ph*2.))*2.*params.z;
  float a=ph*PI/4.;
  float r=.255+.012*breath;
  float s=star8(rot(a)*f,r);
  float oct=max(box(rot(a)*f,r*.72),box(rot(a+PI/4.)*f,r*.72));
  vec2 g=f-sign(f)*.5;             // nearest cell corner
  float sm=star8(rot(-a)*g,.085+.006*breath);
  float wl=.0055;
  float ink=1.-smoothstep(wl-px,wl+px,abs(s));
  ink=max(ink,1.-smoothstep(wl-px,wl+px,abs(sm)));
  float ring=1.-smoothstep(wl*.8-px,wl*.8+px,abs(oct));
  float fill=1.-smoothstep(-px,px,s);
  float reveal=1.-smoothstep(it*1.25-.2,it*1.25,length(uv));
  vec3 col=base.rgb;
  col=mix(col,deep.rgb,.05*smoothstep(.3,1.2,length(uv))); // glaze pools toward the rim
  col=mix(col,accent.rgb,fill*.018*reveal);        // faint cobalt wash in stars
  col=mix(col,accent2.rgb,ring*.30*reveal);        // firuze inner octagon
  col=mix(col,accent.rgb,ink*(.50+.10*breath)*reveal);
  // glaze sheen: one soft diagonal light per period (range keeps the wrap off screen)
  float d=dot(uv,normalize(vec2(1.,.6)))-mix(-2.2,2.2,ph);
  col+=vec3(1.)*.10*params.y*exp(-d*d/.12);
  col*=1.-.07*dot(uv,uv);
  fragColor=vec4(dither(col,fc),1.)*qt_Opacity;
}

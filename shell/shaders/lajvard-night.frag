#version 440
// Simurvan moving wallpaper (ADR 0355): Lajvard Night (the Lapis theme). params.y density, params.z nebula.
// Ported from the approved prototype (GLSL ES 1.00) to GLSL 440 for qsb.
// Every motion is a function of time / period, so the loop is seamless.
// Built to lajvard-night.frag.qsb at package time (packaging/stage.sh).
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
  vec2 drift=vec2(cos(ph),sin(ph));
  float it=easeOut(intro);
  // sky: deeper at the top, a little lighter near the horizon
  vec3 sky=mix(base.rgb,deep.rgb,smoothstep(-.55,.6,uv.y));
  // nebula: warped fbm, drifting on a circle; a diagonal band like the Milky Way
  vec2 q=uv*1.35;
  float w=fbm(q*1.1+drift*.30);
  float n=fbm(q+1.2*vec2(w,-w)+drift*.18+vec2(3.1,1.7));
  float band=exp(-pow((uv.y-.32*uv.x-.04)/.30,2.));
  float neb=smoothstep(-.12,.6,n)*band;
  vec3 nebc=mix(accent2.rgb,glow.rgb,smoothstep(.25,.75,n));
  vec3 col=sky+nebc*neb*params.z*it+accent.rgb*pow(neb,3.)*.10*it;
  // saffron dust, two layers, each cell one grain; twinkle uses whole-number
  // multiples of the phase so the loop closes
  float reveal=smoothstep(it*1.35-.18,it*1.35,length(uv)); reveal=1.-reveal;
  for(int L=0;L<2;L++){
    float s=L==0?26.:60.;
    vec2 p=uv*s+drift*(L==0?.9:1.8);
    vec2 id=floor(p); vec2 h=hash22(id+float(L)*41.);
    vec2 f=fract(p)-.5-(h-.5)*.7;
    float pick=hash12(id*1.7+float(L)*13.);
    float dn=clamp(params.y,.5,2.)-1.;
    float keep=L==0?step(.84-.08*band-.08*dn,pick):step(.70-.25*band-.12*dn,pick)*(.2+.8*band);
    float k=1.+floor(h.x*3.);
    float tw=.55+.45*sin(ph*k+h.y*TAU);
    float r=(L==0?.055:.045)*(.6+.8*h.y);
    float g=exp(-dot(f,f)/(r*r));
    vec3 dc=mix(accent.rgb,glow.rgb,h.x);
    col+=dc*g*keep*tw*(L==0?.85:.45)*reveal;
  }
  // intro: a brief saffron breath at the centre
  col+=accent.rgb*.06*sin(PI*clamp(intro,0.,1.))*exp(-dot(uv,uv)*3.);
  col=mix(base.rgb*.85,col,.25+.75*it);
  col*=1.-.18*dot(uv*.9,uv*.9);
  fragColor=vec4(dither(col,fc),1.)*qt_Opacity;
}

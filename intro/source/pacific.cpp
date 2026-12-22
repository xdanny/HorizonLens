// Pacific, an original multi-plane twilight painting. Output RGB24.
#include <cstdio>
#include <cmath>
#include <algorithm>
#include <cstdint>
using namespace std;
struct C {
 double r,g,b;
 C operator+(C a)const{return {r+a.r,g+a.g,b+a.b};}
 C operator*(double k)const{return {r*k,g*k,b*k};}
};
double sat(double a){return clamp(a,0.,1.);}
double sm(double x){x=sat(x);return x*x*(3-2*x);}
double bell(double x){return exp(-x*x);}
template<typename T>T mix(T a,T b,double t){return a*(1-t)+b*t;}
double noiseHash(int x,int y){
 uint32_t v=uint32_t(x)*15731u+uint32_t(y)*789221u;v^=v>>16;v*=0x7feb352du;v^=v>>15;v*=0x846ca68bu;v^=v>>16;
 return (double(v)/2147483648.-1.);
}
double noise(double x,double y){
 int i=floor(x),j=floor(y);double u=sm(x-i),v=sm(y-j);
 return mix(mix(noiseHash(i,j),noiseHash(i+1,j),u),mix(noiseHash(i,j+1),noiseHash(i+1,j+1),u),v);
}
double fb(double x,double y,int n=7,double d=.54){
 double s=0,a=.55;
 for(int k=0;k<n;k++){s+=a*noise(x,y);a*=d;x=x*2.08+15.2;y=y*2.09-34.4;}return s;
}
constexpr double lake=.785;
C sky(double x,double y){
 double f=fb(x*3+12,y*5-17,6);
 double a=fb(x*4+30,y*22+f*3,7),m=x-.755;
 double h=y+.028*f+.011*a;
 C c=mix(C{12,26,54},C{61,123,181},sm((h+.08)*2.1));
 c=mix(c,C{139,156,204},sm((h-.28)*2.6));
 c=mix(c,C{249,173,146},sm((h-.43)*2.95)*(.14+.86*sm(x*1.35)));
 c=c+C{68,17,9}*(bell(m*3.6)*bell((h-.42)*3));
 c=c+C{77,48,13}*(bell(m*5)*bell((h-.68)*8));
 c=c+C{1,15,23}*(bell((x-.19)*5)*bell((h-.36)*5));
 double cirrus=fb(8*x,85*y+f*4+x*6,7);
 c=c+C{29,16,14}*((cirrus*.67+a)*sm(h*3)*bell((h-.415)*4));
 c=mix(c,C{255,185,158},sm((cirrus+a*.5-.05)*2)*bell((y-.53)*8)*(.08+.27*x));
 return c;
}
// Descending headlands, receding ridge lines and low valley haze.
double edge(double x,int i){
 double u=x*1.8;
 double a=fb(u*4.3,i*9.1+3.1,10,.55),b=fb(u*16,i*16.1,8,.6);
 double ridge[]={.59-.06*bell((x-.18)*8)-.05*bell((x-.92)*5),
 .63-.105*bell((x-.08)*6)+.02*x, .68-.105*bell((x-.979)*6)-.06*bell((x-.48)*11),
 .81-.22*bell((x-.14)*3.3)-.045*bell((x-.32)*12),
 .655+.43*(1.-x)-.066*bell((x-.948)*13),
 .53+.46*x+.02*sin(x*14), .905-.16*bell((x-1.05)*7),
 .715+.37*x};
 double detail[]={.11,.075,.075,.049,.043,.033,.014,.017};
 return ridge[i]+detail[i]*(a+.25*b);
}
C hill(double x,double y,double *e){
 C c=sky(x,y);
 C ink[]={{132,133,180},{99,119,166},{76,102,160},{48,82,138},{47,65,112},{22,53,97},{23,38,74},{8,26,49}};
 double sun=bell(3.*(x-.77));
 for(int i=0;i<8;i++){
   double dy=y-e[i];if(dy<0)continue;
   double v=fb(x*15.+dy*(i%2?7:-8),y*6+31*i,6);
   double w=fb(x*4+i*62,y*55+v*1.8,5);
   double fog=sm((dy+v*.025+w*.018)*8.5);
   C base=ink[i]+C{106,47,9}*(sun*(1-i*.125)*.94)+C{9,11,16}*v;
   base=base+C{40,32,28}*(fog*(1-i*.118));
   base=base+C{12,13,16}*(w*bell((dy-.096)*13));
   c=mix(c,base,sm(dy*1850));
 }return c;
}
int main(){
 const int W=4096,H=2304;
 static unsigned char p[H][W][3];
 for(int i=0;i<W;i++){
   double x=double(i)/W, edges[8];for(int k=0;k<8;k++)edges[k]=edge(x,k);
   for(int j=0;j<H;j++){
     double y=double(j)/H,dy=y-lake;C c;
     if(y<lake)c=hill(x,y,edges);
     else{
       double r=fb(12*x,720*log(1+dy*3),5);
       double ripple=fb(40*x+6*r,740*y,5);
       double d=dy*(.91+.115*r+.038*ripple);
       c=hill(x,lake-d,edges);
       c=mix(c,C{34,77,124}+C{66,19,6}*bell((x-.76)*4),.33);
       c=c+C{36,45,59}*((.25+r*.5+ripple*.3)*bell(dy*10));
       c=c+C{98,75,47}*(sat(.2+r+ripple)*bell((x-.756)*10)*bell(dy*3));
       c=c*(1.-sm(dy*3)*.51);
     }
     double vign=1-.165*(pow(2*x-1,2)+.67*pow(2*y-1,2));
     c=c*vign;
     double grain=(noiseHash(i,j)*.91+noiseHash(j+387,i)*.6);
     auto channel=[&](double v){return (unsigned char)clamp(v+.5+grain,0.,255.);};
     p[j][i][0]=channel(c.r);p[j][i][1]=channel(c.g);p[j][i][2]=channel(c.b);
   }
 }fwrite(p,1,sizeof p,stdout);
}

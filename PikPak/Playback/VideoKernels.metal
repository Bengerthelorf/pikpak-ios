// Metal translation for PikPak iOS. Motion estimation, reconstruction and
// sharpening follow the original pikpak-droid video pipeline (Apache-2.0).
// MuLUT S/D/Y model: Jiacheng Li, Chang Chen, Zhen Cheng and Zhiwei Xiong.
// See mulut.txt in the bundled notices for the model license.
//
// Anime4K CNN weights from the original GLES shaders are covered by:
// MIT License

// Copyright (c) 2019-2021 bloc97
// All rights reserved.

// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:

// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.

// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.


#include <metal_stdlib>
using namespace metal;
typedef texture2d<float, access::sample> Picture;
typedef texture2d<float, access::write> Destination;
constexpr sampler bilinear(coord::normalized, address::clamp_to_edge, filter::linear);
constexpr sampler pointSample(coord::normalized, address::clamp_to_edge, filter::nearest);

inline float2 unit(Picture image) { return 1.0f / float2(image.get_width(), image.get_height()); }
inline float2 grid(Destination dst) { return 1.0f / float2(dst.get_width(), dst.get_height()); }
inline float2 centerUV(Destination dst, uint2 pixel) { return (float2(pixel) + 0.5f) * grid(dst); }
inline bool outside(Destination dst, uint2 pixel) {
    return pixel.x >= dst.get_width() || pixel.y >= dst.get_height();
}
inline float luminance(float3 rgb) { return dot(rgb, float3(0.2126f, 0.7152f, 0.0722f)); }

kernel void anime0(Picture input [[texture(0)]], Destination dst [[texture(1)]],
                   uint2 gid [[thread_position_in_grid]]) {
    if (outside(dst, gid)) return;
    const float2 stepUV = grid(dst);
    const float2 uv = centerUV(dst, gid);
    float4 v = float4(0);
    v += float4x4(float4(-0.0057322932f, 0.12928207f, -0.056848746f, 0.18680117f),
                  float4(-0.0306273f, 0.25602463f, 0.053723164f, 0.20419341f),
                  float4(0.0018709862f, 0.022848232f, -0.04105527f, 0.10169034f),
                  float4(0.0f, 0.0f, 0.0f, 0.0f))
       * input.sample(bilinear, uv + float2(-1, 1) * stepUV);
    v += float4x4(float4(0.009471417f, -0.12957802f, 0.096014425f, 0.21836184f),
                  float4(0.00021601951f, -0.22997683f, 0.23666254f, 0.41192335f),
                  float4(0.021762101f, 0.0047863554f, 0.008233427f, 0.108514786f),
                  float4(0.0f, 0.0f, 0.0f, 0.0f))
       * input.sample(bilinear, uv + float2(-1, 0) * stepUV);
    v += float4x4(float4(-0.01156376f, -0.18988979f, 0.04614705f, -0.044767227f),
                  float4(0.01050636f, -0.26426336f, 0.23741047f, 0.0027636609f),
                  float4(-0.027718676f, -0.14202335f, -0.016650287f, -0.06637125f),
                  float4(0.0f, 0.0f, 0.0f, 0.0f))
       * input.sample(bilinear, uv + float2(-1, -1) * stepUV);
    v += float4x4(float4(0.057809234f, -0.11033858f, 0.056533534f, -0.06292466f),
                  float4(0.13880666f, -0.18710336f, 0.2441031f, -0.25326246f),
                  float4(0.0032683122f, -0.026437074f, 0.0023248852f, 7.640766e-05f),
                  float4(0.0f, 0.0f, 0.0f, 0.0f))
       * input.sample(bilinear, uv + float2(0, 1) * stepUV);
    v += float4x4(float4(-0.49110603f, 0.4429004f, -0.44015464f, -0.41174838f),
                  float4(-0.87738293f, 0.7808468f, -1.0929365f, -0.59699076f),
                  float4(-0.18409836f, 0.185138f, -0.11773224f, -0.17097276f),
                  float4(0.0f, 0.0f, 0.0f, 0.0f))
       * input.sample(bilinear, uv + float2(0, 0) * stepUV);
    v += float4x4(float4(0.10580959f, -0.055947904f, -0.03431237f, -0.080236495f),
                  float4(0.14862584f, -0.15393938f, -0.18872876f, -0.3170681f),
                  float4(0.03559387f, -0.003990826f, 0.021298569f, 0.012844483f),
                  float4(0.0f, 0.0f, 0.0f, 0.0f))
       * input.sample(bilinear, uv + float2(0, -1) * stepUV);
    v += float4x4(float4(-0.040715586f, -0.25781113f, 0.08896714f, -0.1225879f),
                  float4(-0.15790503f, -0.54010904f, 0.29588607f, 0.10401059f),
                  float4(0.003413123f, -0.108357325f, 0.0112870345f, -0.11888622f),
                  float4(0.0f, 0.0f, 0.0f, 0.0f))
       * input.sample(bilinear, uv + float2(1, 1) * stepUV);
    v += float4x4(float4(0.0049315444f, 0.02376202f, -0.08224771f, 0.121118225f),
                  float4(-0.041512914f, -0.027994309f, -0.585988f, -0.069672115f),
                  float4(-0.017247835f, 0.0056576864f, 0.04319012f, 0.055003505f),
                  float4(0.0f, 0.0f, 0.0f, 0.0f))
       * input.sample(bilinear, uv + float2(1, 0) * stepUV);
    v += float4x4(float4(0.37521392f, 0.15916082f, 0.059708964f, 0.19046007f),
                  float4(0.8120325f, 0.38343868f, 0.3436578f, 0.5287958f),
                  float4(0.16570656f, 0.06957687f, 0.014022592f, 0.074799836f),
                  float4(0.0f, 0.0f, 0.0f, 0.0f))
       * input.sample(bilinear, uv + float2(1, -1) * stepUV);
    dst.write(v + float4(-0.01050964f, -0.00939481f, 0.17684458f, 0.027366742f), gid);
}

kernel void anime1(Picture input [[texture(0)]], Destination dst [[texture(1)]],
                   uint2 gid [[thread_position_in_grid]]) {
    if (outside(dst, gid)) return;
    const float2 stepUV = grid(dst);
    const float2 uv = centerUV(dst, gid);
    float4 v = float4(0);
    v += float4x4(float4(-0.011029496f, 0.05866063f, -0.09460646f, -0.017664742f),
                  float4(-0.022488879f, 0.18384217f, -0.00397663f, -0.064733066f),
                  float4(0.08466802f, 0.10667488f, 8.0212536e-05f, 0.0908869f),
                  float4(0.13580276f, 0.00097438256f, 0.12176522f, -0.08218466f))
       * max(input.sample(bilinear, uv + float2(-1, 1) * stepUV), float4(0));
    v += float4x4(float4(0.16062798f, -0.10190268f, 0.03280682f, 0.05621916f),
                  float4(-0.009684231f, -0.08464307f, 0.17058301f, -0.096469186f),
                  float4(0.1967505f, -0.1450099f, 0.093607284f, -0.28240147f),
                  float4(-0.21377413f, 0.10079291f, -0.1741522f, 0.17330575f))
       * max(input.sample(bilinear, uv + float2(-1, 0) * stepUV), float4(0));
    v += float4x4(float4(-0.060160473f, 0.06316997f, 0.0046929033f, -0.049405966f),
                  float4(0.13851729f, 0.06830702f, -0.0586872f, -0.040827133f),
                  float4(0.007052838f, -0.03576886f, -0.111261636f, 0.039155316f),
                  float4(-0.07380389f, -0.09369825f, 0.04471156f, 0.09678487f))
       * max(input.sample(bilinear, uv + float2(-1, -1) * stepUV), float4(0));
    v += float4x4(float4(-0.36683616f, -0.035950605f, -0.24414362f, -0.009159744f),
                  float4(0.19335322f, -0.099253505f, 0.075083904f, -0.00076695543f),
                  float4(0.65291303f, -0.25599423f, 0.19827642f, 0.065899536f),
                  float4(-0.07423247f, -0.068967685f, 0.0050554527f, -0.060272824f))
       * max(input.sample(bilinear, uv + float2(0, 1) * stepUV), float4(0));
    v += float4x4(float4(-0.020688485f, -0.83178276f, 0.11104878f, 0.26454413f),
                  float4(0.13655476f, 0.37675047f, -0.22219229f, -0.01751935f),
                  float4(0.44552696f, 0.92510307f, 0.16063261f, -0.62011045f),
                  float4(0.19366647f, -0.06996067f, -0.2504841f, 0.00803723f))
       * max(input.sample(bilinear, uv + float2(0, 0) * stepUV), float4(0));
    v += float4x4(float4(0.0051537007f, -0.057168536f, -0.16110587f, 0.25232598f),
                  float4(-0.04447099f, 0.11997351f, 0.14808103f, -0.34443566f),
                  float4(-0.26212573f, -0.21970181f, 0.2724405f, 0.21050811f),
                  float4(-0.07949061f, -0.064808235f, -0.21208277f, -0.0042361654f))
       * max(input.sample(bilinear, uv + float2(0, -1) * stepUV), float4(0));
    v += float4x4(float4(-0.0888952f, -0.20169449f, 0.19144905f, -0.016882861f),
                  float4(-0.013283103f, 0.07552998f, -0.24686803f, 0.012453213f),
                  float4(-0.065454446f, -0.016123284f, -0.47316182f, 0.070926026f),
                  float4(0.09219782f, 0.13118166f, 0.074736096f, 0.0077910526f))
       * max(input.sample(bilinear, uv + float2(1, 1) * stepUV), float4(0));
    v += float4x4(float4(0.5832154f, 0.1138069f, -0.039765622f, 0.3182784f),
                  float4(-0.25497997f, 0.0013993139f, 0.39285088f, -0.48511526f),
                  float4(-0.39891505f, -0.19094779f, -0.082146175f, -0.20826934f),
                  float4(0.020590555f, -0.0012490178f, -0.4398621f, 0.14377014f))
       * max(input.sample(bilinear, uv + float2(1, 0) * stepUV), float4(0));
    v += float4x4(float4(0.21917395f, 3.4314657e-05f, 0.25734863f, -0.3433305f),
                  float4(0.015720673f, 0.2676127f, -0.06807297f, 0.15040149f),
                  float4(-0.23638041f, -0.0050233034f, -0.13666134f, 0.4542111f),
                  float4(-0.033572577f, -0.08450588f, -0.23341487f, 0.053490847f))
       * max(input.sample(bilinear, uv + float2(1, -1) * stepUV), float4(0));
    v += float4x4(float4(-0.17482175f, 0.057647135f, 0.33135444f, 0.0850751f),
                  float4(-0.1718849f, -0.0854123f, 0.036795795f, -0.13874969f),
                  float4(-0.10903869f, -0.19007301f, -0.06064334f, -0.03786032f),
                  float4(-0.036696054f, 0.07844446f, 0.012523185f, -0.01562906f))
       * max(-input.sample(bilinear, uv + float2(-1, 1) * stepUV), float4(0));
    v += float4x4(float4(-0.04411997f, -0.10331819f, 0.10050193f, 0.12406485f),
                  float4(0.07431592f, 0.30109692f, -0.17511666f, -0.13263564f),
                  float4(-0.10192587f, 0.07821255f, -0.22415096f, 0.25552443f),
                  float4(0.17881326f, -0.13914281f, 0.109979235f, -0.0016463579f))
       * max(-input.sample(bilinear, uv + float2(-1, 0) * stepUV), float4(0));
    v += float4x4(float4(-0.01911644f, -0.15412527f, 0.028903123f, 0.20831817f),
                  float4(0.00375175f, 0.08110953f, 0.074919395f, -0.17581624f),
                  float4(-0.015677985f, 0.06504228f, 0.08817818f, -0.12518327f),
                  float4(-0.09537373f, 0.028905088f, -0.051288474f, 0.054334078f))
       * max(-input.sample(bilinear, uv + float2(-1, -1) * stepUV), float4(0));
    v += float4x4(float4(0.2852779f, -0.28924024f, 0.36805123f, 0.21079305f),
                  float4(-0.28336474f, 0.1679663f, -0.08641141f, -0.10699407f),
                  float4(-0.16090055f, 0.1287612f, -0.15910125f, 0.05734755f),
                  float4(0.15883245f, 0.0053026294f, 0.080674745f, 0.0505137f))
       * max(-input.sample(bilinear, uv + float2(0, 1) * stepUV), float4(0));
    v += float4x4(float4(0.17639062f, 0.3790122f, -0.19588692f, -0.020314282f),
                  float4(0.26197383f, 0.09014768f, 0.19696823f, -0.41025418f),
                  float4(-0.08308115f, -0.33279485f, -0.22528782f, 0.06172439f),
                  float4(-0.1365661f, -0.13094363f, -0.005086559f, 0.089024484f))
       * max(-input.sample(bilinear, uv + float2(0, 0) * stepUV), float4(0));
    v += float4x4(float4(0.05262993f, 0.0006296959f, 0.1657725f, -0.32591924f),
                  float4(0.12126701f, 0.061543245f, -0.10526848f, 0.041583937f),
                  float4(0.094976954f, 0.09416157f, -0.22019257f, -0.058390073f),
                  float4(-0.2073888f, 0.057273377f, 0.19558284f, 0.004208022f))
       * max(-input.sample(bilinear, uv + float2(0, -1) * stepUV), float4(0));
    v += float4x4(float4(0.30005738f, 0.18478931f, -0.23342943f, 0.22455733f),
                  float4(-0.016488122f, 0.099634305f, 0.31620836f, -0.15731157f),
                  float4(0.09595808f, 0.0013774688f, 0.48273298f, -0.07027936f),
                  float4(-0.18764344f, -0.26194447f, -0.11794225f, -0.012173601f))
       * max(-input.sample(bilinear, uv + float2(1, 1) * stepUV), float4(0));
    v += float4x4(float4(0.117986746f, -0.13846518f, -0.019614812f, -0.3011192f),
                  float4(0.5501164f, 0.3408611f, -0.40090847f, 0.15706886f),
                  float4(0.13050972f, 0.051776595f, 0.20792943f, 0.23389706f),
                  float4(-0.22965533f, -0.053367328f, 0.3911586f, -0.032988597f))
       * max(-input.sample(bilinear, uv + float2(1, 0) * stepUV), float4(0));
    v += float4x4(float4(0.054753624f, -0.008485731f, -0.2451672f, 0.17528129f),
                  float4(0.13657846f, 0.010480436f, 0.07651423f, -0.43316832f),
                  float4(0.12736236f, 0.13804524f, 0.12529011f, -0.30946237f),
                  float4(-0.14423579f, 0.08403089f, 0.24335162f, 0.057288036f))
       * max(-input.sample(bilinear, uv + float2(1, -1) * stepUV), float4(0));
    dst.write(v + float4(0.012077211f, 0.013045883f, 0.0380778f, -0.02908858f), gid);
}

kernel void anime2(Picture input [[texture(0)]], Destination dst [[texture(1)]],
                   uint2 gid [[thread_position_in_grid]]) {
    if (outside(dst, gid)) return;
    const float2 stepUV = grid(dst);
    const float2 uv = centerUV(dst, gid);
    float4 v = float4(0);
    v += float4x4(float4(-0.036115196f, -0.06971895f, -0.07508942f, 0.016036168f),
                  float4(0.12120111f, 0.24536026f, 0.044755507f, -0.20663576f),
                  float4(0.029635755f, -0.15427187f, 0.027148994f, -0.20795093f),
                  float4(0.10170582f, 0.077919215f, 0.66063017f, -0.4632968f))
       * max(input.sample(bilinear, uv + float2(-1, 1) * stepUV), float4(0));
    v += float4x4(float4(-0.0052889925f, -0.019060908f, -0.08660142f, -0.022095207f),
                  float4(-0.08097976f, -0.015142803f, -0.18552722f, -0.078493506f),
                  float4(-0.16293915f, -0.20099808f, -0.08370822f, 0.3701389f),
                  float4(0.09094984f, 0.2487225f, 0.24338846f, 0.044003833f))
       * max(input.sample(bilinear, uv + float2(-1, 0) * stepUV), float4(0));
    v += float4x4(float4(-0.061406493f, -0.017232792f, -0.10917424f, 0.11203319f),
                  float4(0.040699825f, -0.019294346f, 0.084953666f, -0.018133596f),
                  float4(0.07209552f, 0.016069936f, 0.17805555f, -0.089537814f),
                  float4(0.15809004f, 0.1027023f, 0.15044671f, -0.15530108f))
       * max(input.sample(bilinear, uv + float2(-1, -1) * stepUV), float4(0));
    v += float4x4(float4(0.0948676f, -0.040305693f, -0.005591629f, -0.048048403f),
                  float4(-0.07547777f, 0.056606572f, 0.021390207f, 0.32600567f),
                  float4(-0.20805131f, -0.099587254f, 0.029613169f, 0.0092129605f),
                  float4(-0.29429698f, -0.09898621f, 0.44470885f, -0.89487344f))
       * max(input.sample(bilinear, uv + float2(0, 1) * stepUV), float4(0));
    v += float4x4(float4(-0.122259885f, 0.11445877f, 0.06666907f, 0.1869428f),
                  float4(-0.1553992f, -0.1658741f, 0.2988138f, -0.57746625f),
                  float4(-0.34609964f, 0.11169158f, -0.41877756f, 0.38075635f),
                  float4(0.21293911f, 0.09640372f, -0.12754214f, -0.08026104f))
       * max(input.sample(bilinear, uv + float2(0, 0) * stepUV), float4(0));
    v += float4x4(float4(0.15128808f, 0.050087795f, 0.09219755f, -0.18080945f),
                  float4(0.0044571217f, -0.046019405f, -0.1289922f, 0.20305426f),
                  float4(0.19601224f, 0.04667917f, 0.17465587f, 0.027672665f),
                  float4(0.18441725f, 0.06845396f, 0.11288585f, -0.23283863f))
       * max(input.sample(bilinear, uv + float2(0, -1) * stepUV), float4(0));
    v += float4x4(float4(-0.072962f, -0.06639447f, 0.049347494f, -0.1386401f),
                  float4(0.10396071f, 0.08187777f, -0.04280746f, 0.07390891f),
                  float4(0.06628344f, 0.037797406f, 0.021885803f, -0.013147403f),
                  float4(0.22376558f, 0.36243078f, 0.12874891f, -0.0023783944f))
       * max(input.sample(bilinear, uv + float2(1, 1) * stepUV), float4(0));
    v += float4x4(float4(0.074945286f, 0.16045591f, -0.11798349f, 0.12910712f),
                  float4(0.054760084f, -0.095626175f, -0.047832094f, 0.03493912f),
                  float4(0.11817307f, 0.037452437f, -0.14301221f, -0.027356789f),
                  float4(-0.052390423f, 0.11373512f, 0.07686775f, 0.010008694f))
       * max(input.sample(bilinear, uv + float2(1, 0) * stepUV), float4(0));
    v += float4x4(float4(-0.023999173f, -0.091900624f, 0.02388157f, 0.03173873f),
                  float4(0.0065633506f, -0.033716757f, -0.1198324f, 0.12057766f),
                  float4(0.026465805f, -0.07517131f, -0.07760598f, 0.060463097f),
                  float4(0.07345541f, 0.046037503f, 0.21101558f, -0.26785463f))
       * max(input.sample(bilinear, uv + float2(1, -1) * stepUV), float4(0));
    v += float4x4(float4(0.15544604f, -0.03902825f, 0.04630384f, -0.25173616f),
                  float4(-0.0691359f, 0.07476507f, 0.009071253f, 0.089964196f),
                  float4(-0.26539803f, -0.3958477f, -0.22155671f, 0.20735882f),
                  float4(-0.105860494f, -0.003996804f, -0.044815883f, 0.39544627f))
       * max(-input.sample(bilinear, uv + float2(-1, 1) * stepUV), float4(0));
    v += float4x4(float4(0.6169709f, 0.23717614f, -0.37884676f, -0.7484867f),
                  float4(0.020169826f, -0.30718836f, 1.0965588f, -0.20711036f),
                  float4(-0.39149985f, -0.06843563f, -0.06522909f, 0.103805855f),
                  float4(0.03265825f, -0.15137726f, 0.12837899f, -0.01294922f))
       * max(-input.sample(bilinear, uv + float2(-1, 0) * stepUV), float4(0));
    v += float4x4(float4(-0.23638196f, -0.4560866f, -0.11948684f, -0.1464144f),
                  float4(0.10690008f, 0.007835961f, 0.11864342f, -0.13101323f),
                  float4(-0.16509797f, 0.075027354f, 0.08122998f, 0.13451207f),
                  float4(0.0011890623f, 0.052157886f, 0.08372405f, -0.07085038f))
       * max(-input.sample(bilinear, uv + float2(-1, -1) * stepUV), float4(0));
    v += float4x4(float4(-0.21997726f, -0.16488647f, -0.0291317f, 0.17997476f),
                  float4(0.1493211f, 0.027494298f, 0.0034613227f, -0.3207727f),
                  float4(0.18699001f, 0.14728633f, -0.042895135f, -0.07612043f),
                  float4(0.125076f, -0.14714554f, -0.03480009f, -0.22753975f))
       * max(-input.sample(bilinear, uv + float2(0, 1) * stepUV), float4(0));
    v += float4x4(float4(-0.5342686f, -0.7426105f, -0.38294584f, 0.42549992f),
                  float4(0.46053204f, 0.7867879f, 0.106234804f, -0.041163098f),
                  float4(0.5198579f, -0.5219404f, 0.14809476f, -0.41802374f),
                  float4(0.06810794f, -0.15122683f, -0.047409f, 0.13178343f))
       * max(-input.sample(bilinear, uv + float2(0, 0) * stepUV), float4(0));
    v += float4x4(float4(-0.50428164f, 0.18220626f, 0.35510704f, -0.081787474f),
                  float4(0.03155813f, 0.019284263f, 0.0032388573f, -0.20513348f),
                  float4(-0.05385551f, 0.17803182f, -0.26206362f, 0.2870375f),
                  float4(0.008557827f, 0.08401449f, -0.027598893f, -0.010791235f))
       * max(-input.sample(bilinear, uv + float2(0, -1) * stepUV), float4(0));
    v += float4x4(float4(0.16657415f, 0.067647465f, 0.093076974f, -0.14438486f),
                  float4(-0.10017002f, 0.0022367141f, 0.03250936f, -0.052794546f),
                  float4(-0.009178676f, -0.019673595f, -0.0016697067f, -0.15424626f),
                  float4(-0.112123474f, -0.11079971f, 0.011987111f, -0.11747758f))
       * max(-input.sample(bilinear, uv + float2(1, 1) * stepUV), float4(0));
    v += float4x4(float4(-0.023021797f, -0.058703423f, -0.037978355f, -0.062433913f),
                  float4(-0.13130441f, 0.048656322f, 0.056839373f, 0.109036915f),
                  float4(-0.07823158f, 0.14785293f, 0.058555078f, -0.11679035f),
                  float4(-0.14002073f, 0.07395252f, 0.098268874f, -0.06710464f))
       * max(-input.sample(bilinear, uv + float2(1, 0) * stepUV), float4(0));
    v += float4x4(float4(0.14906375f, 0.030001195f, -0.10338215f, 0.0662968f),
                  float4(-0.161953f, -0.13682815f, 0.09563142f, 0.009514228f),
                  float4(-0.009491218f, 0.06737101f, -0.1393389f, 0.15231515f),
                  float4(-0.073147796f, 0.00767062f, 0.028675212f, 0.014213088f))
       * max(-input.sample(bilinear, uv + float2(1, -1) * stepUV), float4(0));
    dst.write(v + float4(0.018736731f, -0.0026039074f, 0.050130025f, -0.055364225f), gid);
}

kernel void anime3(Picture input [[texture(0)]], Destination dst [[texture(1)]],
                   uint2 gid [[thread_position_in_grid]]) {
    if (outside(dst, gid)) return;
    const float2 stepUV = grid(dst);
    const float2 uv = centerUV(dst, gid);
    float4 v = float4(0);
    v += float4x4(float4(0.019100675f, -0.014241565f, 0.004667036f, -0.03865062f),
                  float4(0.106731094f, 0.026099661f, 0.014594411f, -0.011881356f),
                  float4(0.0040967264f, -0.004626336f, 0.006469508f, 0.010875305f),
                  float4(-0.033909045f, -0.085905954f, 0.07861378f, 0.019452631f))
       * max(input.sample(bilinear, uv + float2(-1, 1) * stepUV), float4(0));
    v += float4x4(float4(0.20777655f, -0.060354974f, 0.0023840065f, -0.064121604f),
                  float4(-0.17397617f, 0.019293457f, -0.09707183f, 0.080641985f),
                  float4(0.01025124f, -0.017382381f, 0.008661793f, -0.010995665f),
                  float4(0.21943407f, -0.115574986f, 0.14471593f, -0.068836235f))
       * max(input.sample(bilinear, uv + float2(-1, 0) * stepUV), float4(0));
    v += float4x4(float4(0.057942886f, -0.06311754f, 0.2253396f, -0.04159292f),
                  float4(-0.020731755f, 0.007877151f, 0.041525815f, 0.025278691f),
                  float4(0.03041967f, -0.025137542f, 0.024364179f, -0.024543528f),
                  float4(0.029438615f, -0.015506873f, 0.081686f, -0.07812221f))
       * max(input.sample(bilinear, uv + float2(-1, -1) * stepUV), float4(0));
    v += float4x4(float4(0.054237515f, 0.0676094f, -0.0047708177f, 0.0043467237f),
                  float4(-0.10032304f, -0.020498628f, 0.04240586f, 0.07272254f),
                  float4(0.0784221f, 0.017945962f, -0.022310399f, -0.013134622f),
                  float4(0.015638694f, -0.10001543f, 0.1043031f, 0.05898838f))
       * max(input.sample(bilinear, uv + float2(0, 1) * stepUV), float4(0));
    v += float4x4(float4(-0.021652509f, 0.35796642f, 0.059497777f, 0.23948468f),
                  float4(0.15454951f, -0.10017235f, -0.19072174f, -0.44812536f),
                  float4(-0.03974552f, 0.04529369f, 0.22207436f, 0.026222564f),
                  float4(-0.09705454f, 0.5623026f, -0.3354105f, -0.017278556f))
       * max(input.sample(bilinear, uv + float2(0, 0) * stepUV), float4(0));
    v += float4x4(float4(-0.053682446f, -0.03411237f, -0.09399936f, 0.15128824f),
                  float4(-0.07463f, -0.042020727f, 0.0031783928f, 0.13481957f),
                  float4(-0.07731454f, 0.044114403f, -0.23085599f, 0.060444202f),
                  float4(-0.15015422f, 0.0018040676f, -0.18684982f, 0.2812511f))
       * max(input.sample(bilinear, uv + float2(0, -1) * stepUV), float4(0));
    v += float4x4(float4(0.0029329916f, 0.001596018f, 0.0007512241f, 0.016544111f),
                  float4(-0.04876942f, -0.05272409f, 0.037884697f, 0.049948208f),
                  float4(0.015518177f, 0.11368592f, -0.03815777f, -0.013149978f),
                  float4(-0.027638039f, 0.107719295f, -0.04115787f, 0.02745414f))
       * max(input.sample(bilinear, uv + float2(1, 1) * stepUV), float4(0));
    v += float4x4(float4(0.016691081f, 0.010204119f, 0.04078854f, 0.01613337f),
                  float4(0.03325829f, 0.0114824055f, -0.017286912f, -0.07284126f),
                  float4(-0.110984206f, -0.21041764f, 0.0089543555f, 0.18986733f),
                  float4(0.01537506f, -0.2059135f, 0.029074017f, 0.013117443f))
       * max(input.sample(bilinear, uv + float2(1, 0) * stepUV), float4(0));
    v += float4x4(float4(0.013965926f, 0.029871881f, 0.0034499036f, -0.011343668f),
                  float4(0.022120327f, -0.0068748263f, 0.009324342f, -0.039081004f),
                  float4(0.08032371f, 0.050809264f, 0.035050742f, -0.2032847f),
                  float4(0.06305391f, -0.021958945f, 0.038569167f, -0.22465245f))
       * max(input.sample(bilinear, uv + float2(1, -1) * stepUV), float4(0));
    v += float4x4(float4(0.046307724f, -0.012419472f, 0.007673863f, -0.042344846f),
                  float4(0.011042414f, 0.016994251f, -0.018166406f, -0.016955731f),
                  float4(-0.13240299f, 0.01768431f, -0.027607648f, 0.0699927f),
                  float4(-0.02840628f, 0.004414203f, 0.0049618417f, 0.011084679f))
       * max(-input.sample(bilinear, uv + float2(-1, 1) * stepUV), float4(0));
    v += float4x4(float4(-0.119954154f, -0.007455482f, -0.031108133f, -0.009946449f),
                  float4(0.0077065965f, 0.01660345f, 0.032943666f, 0.016376585f),
                  float4(0.10273124f, 0.1556573f, -0.24643841f, 0.107307844f),
                  float4(-0.068235755f, 0.0561896f, -0.0104672015f, 0.042693343f))
       * max(-input.sample(bilinear, uv + float2(-1, 0) * stepUV), float4(0));
    v += float4x4(float4(-0.01634601f, 0.04195375f, -0.10401894f, 0.047641944f),
                  float4(-0.034602515f, -0.0034419263f, -0.010457858f, 0.015194475f),
                  float4(-0.03962551f, -0.030031368f, 0.16036317f, 0.019283568f),
                  float4(-0.05877721f, 0.016504882f, -0.15523468f, 0.018161612f))
       * max(-input.sample(bilinear, uv + float2(-1, -1) * stepUV), float4(0));
    v += float4x4(float4(-0.08083991f, 0.0024665035f, -0.049373373f, 0.030371357f),
                  float4(0.0113322195f, -0.014676956f, 0.011646689f, -0.01142667f),
                  float4(0.124930486f, 0.06625774f, -0.045840867f, -0.009693036f),
                  float4(-0.012649251f, -0.07388084f, 0.008790075f, 0.0013844534f))
       * max(-input.sample(bilinear, uv + float2(0, 1) * stepUV), float4(0));
    v += float4x4(float4(-0.33941835f, -0.2763476f, -0.118311435f, -0.063535266f),
                  float4(0.20936015f, 0.13731301f, 0.13443594f, 0.07464433f),
                  float4(0.059650812f, -0.36973104f, 0.16444235f, -0.37082872f),
                  float4(0.06432777f, -0.18283032f, -0.044489607f, -0.13895285f))
       * max(-input.sample(bilinear, uv + float2(0, 0) * stepUV), float4(0));
    v += float4x4(float4(0.13533665f, 0.08268915f, -0.03675727f, -0.14348659f),
                  float4(0.0186255f, -0.05051692f, 0.056702953f, 0.0061717895f),
                  float4(0.047663026f, -0.088188455f, 0.23254345f, -0.014015464f),
                  float4(0.08400204f, -0.0073777726f, 0.2202068f, -0.12366078f))
       * max(-input.sample(bilinear, uv + float2(0, -1) * stepUV), float4(0));
    v += float4x4(float4(0.04361004f, 0.046543695f, 0.0064863074f, -0.03358146f),
                  float4(-0.022602187f, 0.018138997f, -0.011071864f, 0.010244091f),
                  float4(-0.019814799f, -0.17250171f, 0.040823266f, -0.040131986f),
                  float4(0.010125854f, 0.020660749f, 0.0020435036f, -0.010819304f))
       * max(-input.sample(bilinear, uv + float2(1, 1) * stepUV), float4(0));
    v += float4x4(float4(-0.004810193f, -0.11286074f, 0.051985834f, 0.04788631f),
                  float4(-0.023950428f, 0.036145125f, -0.038203828f, 0.052401308f),
                  float4(0.022986965f, 0.26420745f, -0.06076917f, -0.09252999f),
                  float4(0.03164547f, 0.15652153f, -0.037934f, -0.0035418556f))
       * max(-input.sample(bilinear, uv + float2(1, 0) * stepUV), float4(0));
    v += float4x4(float4(0.03358366f, -0.005219482f, 0.007060882f, -0.06569114f),
                  float4(-0.02941682f, 0.00966056f, -0.0153679885f, 0.019905418f),
                  float4(-0.107232265f, -0.03405676f, -0.044340115f, 0.26892832f),
                  float4(-0.04723829f, -0.02589829f, 0.004563232f, 0.19318114f))
       * max(-input.sample(bilinear, uv + float2(1, -1) * stepUV), float4(0));
    dst.write(v + float4(-0.00346731f, -0.0046263863f, -0.004627155f, -0.0057769152f), gid);
}
// Subpixel shuffle. Invert y within each 2x2 block, matching the conversion
// from the lower-left GL origin used by the learned kernels to a CVPixelBuffer.
inline float animeTap(Picture features, int2 p) {
    int2 extent = int2(features.get_width(), features.get_height()) * 2;
    p = clamp(p, int2(0), extent - 1);
    float4 block = features.read(uint2(p / 2));
    return block[(p.x & 1) + (1 - (p.y & 1)) * 2];
}

kernel void animeResidual(Picture features [[texture(0)]], Destination dst [[texture(1)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (outside(dst, gid)) return;
    float2 coord = centerUV(dst, gid) * 2.0f / unit(features) - 0.5f;
    int2 xy = int2(floor(coord));
    float2 phase = fract(coord);
    float a = mix(animeTap(features, xy), animeTap(features, xy + int2(1,0)), phase.x);
    float b = mix(animeTap(features, xy + int2(0,1)), animeTap(features, xy + 1), phase.x);
    dst.write(float4(mix(a, b, phase.y)), gid);
}

// Packed MuLUT step-16 lattice. The first table stores S/D/Y in three
// channels. The second stores four output rows across four horizontal tiles.
inline float weight(Picture lut, float4 levels, int mode, float2 phase, bool inputStage) {
    uint2 address = uint2(levels.z * 17.0f + levels.w, levels.x * 17.0f + levels.y);
    if (inputStage) return lut.read(address)[mode] * 255.0f - 128.0f;
    float2 p = clamp(phase, float2(0), float2(3));
    uint row = uint(p.y);
    address.y += uint(mode) * 289u;
    address.x += row * 289u;
    float4 values = lut.read(address);
    if (row < 3u && fract(p.y) > 0.0001f) {
        values = mix(values, lut.read(address + uint2(289, 0)), fract(p.y));
    }
    float4 mask = max(float4(0), 1.0f - abs(float4(0, 1, 2, 3) - p.x));
    return dot(values, mask) * 255.0f - 128.0f;
}

struct Corner { float value; float4 axis; };
inline void orderCorners(thread Corner &a, thread Corner &b) {
    if (a.value < b.value) {
        Corner temp = a;
        a = b;
        b = temp;
    }
}

inline float simplex(Picture lut, float4 values, int mode, float2 phase, bool first) {
    float4 base = floor(values);
    float4 fraction = fract(values);
    Corner a = { fraction.x, float4(1, 0, 0, 0) };
    Corner b = { fraction.y, float4(0, 1, 0, 0) };
    Corner c = { fraction.z, float4(0, 0, 1, 0) };
    Corner d = { fraction.w, float4(0, 0, 0, 1) };
    orderCorners(a, b);
    orderCorners(c, d);
    orderCorners(a, c);
    orderCorners(b, d);
    orderCorners(b, c);
    return (1.0f - a.value) * weight(lut, base, mode, phase, first)
         + (a.value - b.value) * weight(lut, base + a.axis, mode, phase, first)
         + (b.value - c.value) * weight(lut, base + a.axis + b.axis, mode, phase, first)
         + (c.value - d.value) * weight(lut, base + a.axis + b.axis + c.axis, mode, phase, first)
         + d.value * weight(lut, base + 1.0f, mode, phase, first);
}

inline float modelSample(Picture src, float2 uv, bool first) {
    float3 rgb = src.sample(bilinear, uv).rgb;
    float y = first ? luminance(rgb) : rgb.r;
    return floor(saturate(y) * 255.0f + 0.5f) / 16.0f;
}

inline float estimate(Picture src, Picture lut, float2 uv, float2 texel, bool first) {
    float2 pixel = uv / texel;
    float2 center = (floor(pixel) + 0.5f) * texel;
    float2 phase = fract(pixel) * 4.0f - 0.5f;
    float2 dx = float2(texel.x, 0);
    float2 dy = float2(0, texel.y);
    float a = modelSample(src, center, first);
    float sum = 0;
    for (int turn = 0; turn < 4; ++turn) {
        float4 s = float4(a, modelSample(src, center + dx, first), modelSample(src, center + dy, first),
                          modelSample(src, center + dx + dy, first));
        float4 d = float4(a, modelSample(src, center + 2.0f * dx, first),
                          modelSample(src, center + 2.0f * dy, first),
                          modelSample(src, center + 2.0f * (dx + dy), first));
        float4 y = float4(a, s.w, modelSample(src, center + 2.0f * dx + dy, first),
                          modelSample(src, center + dx + 2.0f * dy, first));
        sum += simplex(lut, s, 0, phase, first) + simplex(lut, d, 1, phase, first) + simplex(lut, y, 2, phase, first);
        float2 oldX = dx;
        dx = dy;
        dy = -oldX;
        phase = float2(phase.y, 3.0f - phase.x);
    }
    return sum;
}

kernel void cinemaFeatures(Picture src [[texture(0)]], Picture lut [[texture(1)]], Destination dst [[texture(2)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (outside(dst, gid)) return;
    float sum = estimate(src, lut, centerUV(dst, gid), grid(dst), true);
    float feature = floor(clamp(sum / 12.0f + 127.0f, 0.0f, 255.0f) + 0.5f) / 255.0f;
    dst.write(float4(feature), gid);
}

kernel void cinemaResidual(Picture src [[texture(0)]], Picture features [[texture(1)]],
                           Picture lut [[texture(2)]], Destination dst [[texture(3)]],
                           uint2 gid [[thread_position_in_grid]]) {
    if (outside(dst, gid)) return;
    float2 uv = centerUV(dst, gid);
    float2 texel = unit(features);
    float sum = estimate(features, lut, uv, texel, false);
    float2 gridPoint = uv / texel - 0.5f;
    float2 base = (floor(gridPoint) + 0.5f) * texel;
    float2 t = fract(gridPoint);
    float3 left = src.sample(bilinear, base).rgb;
    float3 right = src.sample(bilinear, base + float2(texel.x, 0)).rgb;
    float3 lower = src.sample(bilinear, base + float2(0, texel.y)).rgb;
    float3 corner = src.sample(bilinear, base + texel).rgb;
    float reconstructed = luminance(mix(mix(left, right, t.x), mix(lower, corner, t.x), t.y));
    dst.write(float4(saturate(sum / 765.0f) - reconstructed), gid);
}

kernel void applyResidual(Picture original [[texture(0)]], Picture residual [[texture(1)]],
                          Destination dst [[texture(2)]], constant float4 &param [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (outside(dst, gid)) return;
    float2 uv = centerUV(dst, gid);
    float3 color = original.sample(bilinear, uv).rgb;
    float addition = residual.sample(bilinear, uv).r * param.x;
    dst.write(float4(saturate(color + addition), 1.0f), gid);
}

kernel void resizeVideo(Picture src [[texture(0)]], Destination dst [[texture(1)]],
                        uint2 gid [[thread_position_in_grid]]) {
    if (!outside(dst, gid)) dst.write(src.sample(bilinear, centerUV(dst, gid)), gid);
}

kernel void sharpenVideo(Picture src [[texture(0)]], Destination dst [[texture(1)]],
                         constant float4 &param [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (outside(dst, gid)) return;
    float2 uv = centerUV(dst, gid);
    float2 d = unit(src);
    float3 color = src.sample(bilinear, uv).rgb;
    float y = luminance(color);
    float a = luminance(src.sample(bilinear, uv - float2(d.x, 0)).rgb);
    float b = luminance(src.sample(bilinear, uv + float2(d.x, 0)).rgb);
    float c = luminance(src.sample(bilinear, uv - float2(0, d.y)).rgb);
    float e = luminance(src.sample(bilinear, uv + float2(0, d.y)).rgb);
    float detail = y - 0.25f * (a + b + c + e);
    float gate = smoothstep(2.0f / 255.0f, 7.0f / 255.0f, abs(detail));
    float gain = clamp(detail * gate * 0.45f, -10.0f / 255.0f, 10.0f / 255.0f);
    float low = min(y, min(min(a, b), min(c, e)));
    float high = max(y, max(max(a, b), max(c, e)));
    float delta = clamp(y + gain, low - 2.0f / 255.0f, high + 2.0f / 255.0f) - y;
    float room = min(color.r, min(color.g, color.b));
    float headroom = 1.0f - max(color.r, max(color.g, color.b));
    dst.write(float4(color + clamp(delta, -room, headroom) * param.x, 1.0f), gid);
}
struct Patch {
    float center;
    float4 neighbors;
};
inline Patch neighborhood(Picture src, float2 uv, float2 texel) {
    float2 dx = float2(5.0f * texel.x, 0);
    float2 dy = float2(0, 5.0f * texel.y);
    Patch result;
    result.center = luminance(src.sample(bilinear, uv).rgb);
    result.neighbors = float4(luminance(src.sample(bilinear, uv - dx).rgb),
                              luminance(src.sample(bilinear, uv + dx).rgb),
                              luminance(src.sample(bilinear, uv - dy).rgb),
                              luminance(src.sample(bilinear, uv + dy).rgb));
    return result;
}
inline float costAt(Picture target, Patch ref, float2 uv, float2 delta, float2 texel) {
    Patch other = neighborhood(target, uv + delta * texel, texel);
    float error = abs(ref.center - other.center) + dot(abs(ref.neighbors - other.neighbors), float4(1));
    return error * 0.2f + length(delta) * 0.0004f;
}
inline bool shotChange(Picture a, Picture b) {
    int changed = 0;
    float sum = 0;
    for (int y = 1; y <= 3; ++y) {
        for (int x = 1; x <= 3; ++x) {
            float2 uv = float2(x, y) * 0.25f;
            float3 diff = abs(a.sample(bilinear, uv).rgb - b.sample(bilinear, uv).rgb);
            float amount = dot(diff, float3(1.0f / 3.0f));
            if (amount >= 0.24f) ++changed;
            sum += amount;
        }
    }
    return changed >= 7 && sum >= 2.7f;
}

// Estimate the flow once per pair on a roughly 20x20-pixel grid. Signed
// half-float textures retain the displacement without an 8-bit packing step.
kernel void motionMap(Picture a [[texture(0)]], Picture b [[texture(1)]], Destination dst [[texture(2)]],
                      uint2 gid [[thread_position_in_grid]]) {
    if (outside(dst, gid)) return;
    if (shotChange(a, b)) { dst.write(float4(0), gid); return; }
    float2 uv = centerUV(dst, gid);
    float2 texel = unit(a);
    Patch ref = neighborhood(a, uv, texel);
    float2 best = float2(0);
    float cost = costAt(b, ref, uv, best, texel);
    if (cost > 0.004f) {
        float stepSize = clamp(float(max(a.get_width(), a.get_height())) / 320.0f, 3.0f, 6.0f);
        for (int pass = 0; pass < 3; ++pass) {
            float2 anchor = best;
            int radius = pass == 0 ? 2 : 1;
            float stride = pass == 0 ? stepSize : (pass == 1 ? 2.0f : 1.0f);
            for (int y = -radius; y <= radius; ++y) {
                for (int x = -radius; x <= radius; ++x) {
                    float2 candidate = anchor + float2(x, y) * stride;
                    float test = costAt(b, ref, uv, candidate, texel);
                    if (test < cost) { best = candidate; cost = test; }
                }
            }
        }
    }
    dst.write(float4(best, cost, 1), gid);
}

kernel void betweenFrames(Picture a [[texture(0)]], Picture b [[texture(1)]],
                          Picture forward [[texture(2)]], Picture backward [[texture(3)]],
                          Destination dst [[texture(4)]], constant float4 &param [[buffer(0)]],
                          uint2 gid [[thread_position_in_grid]]) {
    if (outside(dst, gid)) return;
    float t = param.x;
    float2 uv = centerUV(dst, gid);
    float4 f = forward.sample(bilinear, uv);
    float4 left = a.sample(bilinear, uv);
    float4 right = b.sample(bilinear, uv);
    if (f.a < 0.5f) { dst.write(t < 0.5f ? left : right, gid); return; }
    float4 r = backward.sample(bilinear, uv);
    float4 blend = mix(left, right, t);
    float trust = (1.0f - smoothstep(0.8f, 2.5f, length(f.xy + r.xy)))
                * (1.0f - smoothstep(0.014f, 0.05f, max(f.b, r.b)))
                * (1.0f - smoothstep(8.0f, 14.0f, max(length(f.xy), length(r.xy))));
    float2 texel = unit(a);
    float2 first = uv - f.xy * t * texel;
    float2 second = uv - r.xy * (1.0f - t) * texel;
    float2 edge = 0.5f * texel;
    if (trust < 0.01f || any(min(first, second) < edge) || any(max(first, second) > 1.0f - edge)) {
        dst.write(blend, gid);
        return;
    }
    float4 predictedA = a.sample(bilinear, first);
    float4 predictedB = b.sample(bilinear, second);
    float3 delta = abs(predictedA.rgb - predictedB.rgb);
    trust *= 1.0f - smoothstep(0.025f, 0.12f, max(delta.r, max(delta.g, delta.b)));
    dst.write(mix(blend, mix(predictedA, predictedB, t), trust), gid);
}

kernel void presentVideo(Picture src [[texture(0)]], Destination dst [[texture(1)]],
                         constant float4 &param [[buffer(0)]], uint2 gid [[thread_position_in_grid]]) {
    if (outside(dst, gid)) return;
    float2 outSize = float2(dst.get_width(), dst.get_height());
    float2 fit = outSize * unit(src);
    float zoom = param.x > 0.5f ? max(fit.x, fit.y) : min(fit.x, fit.y);
    float2 uv = (centerUV(dst, gid) - 0.5f) * fit / zoom + 0.5f;
    if (any(uv < float2(0)) || any(uv > float2(1))) { dst.write(float4(0, 0, 0, 1), gid); return; }
    dst.write(float4(src.sample(bilinear, uv).rgb, 1.0f), gid);
}

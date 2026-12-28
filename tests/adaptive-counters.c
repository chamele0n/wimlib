/* SPDX-License-Identifier: LGPL-2.1-or-later */
#include "../src/adaptive.c"
int wgpu_adapter(struct gpu_search *g,void *id,char *name,unsigned cap)
{
    (void)g;(void)id;(void)name;(void)cap;
    return 0;
}
int main(void)
{
    PDH_FMT_COUNTERVALUE_ITEM_W v[5]={0};
    const wchar_t *token=L"luid_0x00000000_0x0000d286_";
    v[0].szName=L"pid_12_luid_0x00000000_0x0000D286_phys_0_eng_11_engtype_Cuda";
    v[1].szName=L"pid_11_luid_0x00000000_0x0000d286_phys_0_eng_11_engtype_cuda";
    v[2].szName=L"pid_10_luid_0x00000000_0x0000d286_phys_0_eng_12_engtype_compute_1";
    v[3].szName=L"pid_11_luid_0x00000000_0x0000d287_phys_0_eng_11_engtype_cuda";
    v[4].szName=v[0].szName;
    v[4].FmtValue.CStatus=PDH_CSTATUS_INVALID_DATA;
    for(int i=0;i<5;i++) v[i].FmtValue.doubleValue=i<2?30:i==2?40:99;
    unsigned matches;
    if(counter_items(GPU,token,v,5,&matches)!=60 || matches!=3) return 1;
    v[0].szName=L"luid_0x00000000_0x0000D286_phys_0";
    v[0].FmtValue.doubleValue=1048576;
    if(counter_items(DEDICATED,token,v,1,&matches)!=1 || matches!=1) return 2;
    if(counter_items(GPU,token,v,1,&matches)!=-1) return 3;
    struct wait_meter m={0};
    meter_event(&m,2,-1);
    meter_event(&m,1,1);
    (void)meter_sample(&m);
    Sleep(2);
    if(meter_sample(&m)!=50) return 4;
    meter_event(&m,1,-1);
    (void)meter_sample(&m);
    Sleep(2);
    if(meter_sample(&m)!=0) return 5;
    meter_event(&m,1,0);
    meter_event(&m,0,1);
    (void)meter_sample(&m);
    Sleep(2);
    if(meter_sample(&m)!=100) return 6;
    puts("PDH instances and active wait accounting passed.");
    return 0;
}

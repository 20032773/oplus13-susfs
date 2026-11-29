### AnyKernel3 Ramdisk Mod Script
## minatooplus13：只替換 boot 分區裡的內核（Image），不動 ramdisk，不寫其他分區

### AnyKernel setup
# global properties
properties() { '
kernel.string=minatooplus13 @KVER@
do.devicecheck=1
do.modules=0
do.systemless=0
do.cleanup=1
do.cleanuponabort=1
device.name1=dodge
device.name2=OP5D0DL1
device.name3=OP5D55L1
device.name4=
device.name5=
supported.versions=
supported.patchlevels=
supported.vendorpatchlevels=
'; } # end properties

### AnyKernel install
# boot shell variables
BLOCK=boot;
IS_SLOT_DEVICE=1;
RAMDISK_COMPRESSION=auto;
PATCH_VBMETA_FLAG=auto;

# import functions/variables and setup patching - see for reference (DO NOT REMOVE)
. tools/ak3-core.sh;

# boot install
split_boot; # 只拆出 kernel，不解 ramdisk
flash_boot; # 只寫回 boot；不呼叫 write_boot，所以不會寫 vendor_dlkm / system_dlkm / dtbo
## end boot install

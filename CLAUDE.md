# minatooplus13 內核編譯專案：給 Claude 的工作規則

全程用繁體中文回覆。使用者從 Android 4 時代就在刷機，懂 fastboot、recovery、root；內核編譯主要靠 Claude。

## 專案目標
一加 13（dodge，SM8750，陸版刷國際版，備用機）在官方 LineageOS 24 上使用的自編內核：
component1 builtin + component2 + component3，ThinLTO + AutoFDO，打包成只替換 boot 內核的 AnyKernel3 刷機包。
只針對官方 LOS 24（不考慮 RR、crDroid、OOS）。編譯一律在 GitHub Actions 上跑；使用者電腦只負責建檔、推送、同步元件鏡像、用 gh 觸發與監看。
使用者喜歡追最新版，但一定要保留一組「已知正常」的版本（versions.lock）可以退回。

元件代稱：base（內核）、modules、component1（SukiSU Nova）、component2（SUSFS）、component3（Baseband Guard）。

## 命名規則（重要）
內核名稱 minatooplus13。下列地方只能出現 minatooplus13、內核版本號和日期，不能出現
root、su、ksu、kernelsu、sukisu、nova、susfs、magisk、hide：
- uname -r：剛好是 `<內核版本>-minatooplus13`（例如 6.6.144-minatooplus13），後面不能有 hash、+、-dirty
  - fragment：CONFIG_LOCALVERSION="-minatooplus13"、CONFIG_LOCALVERSION_AUTO=n
  - make 加 `LOCALVERSION=`（空值，setlocalversion 才不加 +）
  - scripts/setlocalversion 的 `printf '%s' -dirty` 改成 `printf '%s' ''`
- /proc/version 的 user@host：預設 minato@minatooplus13，可用 repo variables（KBUILD_BUILD_USER / KBUILD_BUILD_HOST）覆寫
- AnyKernel3 kernel.string：`minatooplus13 <內核版本>`
- 刷機包：`minatooplus13-<內核版本>-<YYYYMMDD-HHMM>.zip`，同名 .config 與 .txt
- txt 只用中性代稱，只記 ref 和 commit，不寫專案名稱和網址
- workflow / job / step / artifact / release / tag 名稱、README、commit 訊息（用「內核編譯專案」「元件」這類詞）
- 元件鏡像：放在本專案私人 repo 的分支 mirror/c1/<分支>、mirror/c2/<分支>（2026-11-28 使用者選擇，取代原本的獨立 repo minatooplus13-c1；
  原因是 Actions 的 GITHUB_TOKEN 讀不到其他私人 repo，獨立 repo 需要另建 fine-grained token。舊的 minatooplus13-c1 repo 已不使用）

例外：編譯腳本與設定檔本來就要寫出元件網址和設定名稱（CONFIG_KSU 等），所以 repo 都是私人的。
不要為了改名去改元件內部的程式碼、字串或識別名稱（會讓管理器不相容）。
build.sh 會自動檢查 uname、user@host、zip 檔名、kernel.string、txt 內容，違規就讓流程失敗。

## 硬性規則（不可違反）
1. 不超頻、不改溫控、不改充電：不碰頻率表、thermal、快充電流、電池相關設定。
2. 不能改動 KMI：vendor_dlkm / system_dlkm 模組是 LOS 自己編的，匯出符號 CRC 一變就載不進來（Wi-Fi、相機、指紋、藍牙會壞）。每次改動都要跑 KMI 比對。
3. 只刷 Image，只有 =y 的選項有效；=m 的東西（zram、zsmalloc、WALT、藍牙…）來自 LOS，改了沒用。
4. CONFIG_HZ 維持 250。
5. 不關除錯選項：SCHED_DEBUG、SCHEDSTATS、PAGE_OWNER、SLUB_DEBUG、KFENCE、KASAN_HW_TAGS、DEBUG_FS（會改結構體、破壞 KMI）。
6. 不加：-O3、Polly、Full LTO、BORE、LZ4KD 或任何改內核標頭的 ZRAM 補丁、HMBIRD/Fengchi、add_timeout_wakelocks_globally、force_tcp_nodelay、ext4 補丁（/data、/metadata 是 f2fs）。
7. AnyKernel3 只寫 boot，絕不寫 xbl、abl、modem、super 或其他分區（anykernel.sh 只用 split_boot + flash_boot，不用 write_boot）。
8. CONFIG_BBG_BLOCK_BOOT、CONFIG_BBG_BLOCK_RECOVERY 保持 n。
9. （2026-11-29 使用者取消原規則）可以直接執行 adb 指令（讀取、安裝 App 等）；刷寫分區（boot、fastboot、dd 到 by-name）前先跟使用者確認一句。
10. 不自己 sudo 安裝套件；缺什麼列給使用者（Actions VM 裡用 apt 安裝不在此限）。
11. 遇到 KMI 變動、補丁套不上、UAPI 版本對不上、或想改設計時，先停下來說明原因和選項，不要硬蓋過去（例如不要用 __GENKSYMS__ 掩蓋 CRC 變動）。
12. 不把任何 token 或金鑰 commit 進 repo。

## 原始碼與整合方式
- base：https://github.com/LineageOS/android_kernel_oneplus_sm8750 分支 lineage-24.0（6.6.144，含 ASB-2026-11-02）。
  2026-11-28 最新 commit 01ee97578159（11-07）。
- modules：https://github.com/LineageOS/android_kernel_oneplus_sm8750-modules lineage-24.0，必須 clone 在內核旁邊、資料夾名稱 sm8750-modules
  （內核裡十幾個符號連結指到 ../../../sm8750-modules，少了 Kconfig 會報錯）。2026-11-28 最新 95464088e045（11-22）。
- LOS 官方 build 的 /proc/version 帶 -g<12碼hash> = 該版 LOS 的內核 commit，可直接當 KERNEL_REF（build.sh 會用 GitHub API 解析縮寫 hash）。
- component1：clone 成內核根目錄 KernelSU/（完整歷史 + 本地 main），再 `sh KernelSU/kernel/setup.sh <commit>`。
- component2：https://gitlab.com/simonpunk/susfs4ksu.git gki-android15-6.6（v2.4.0，2026-11-28 為 f98f0822）。
  kernel_patches/fs/* → fs/，kernel_patches/include/linux/* → include/linux/，只套 50_add_susfs_in_gki-android15-6.6.patch。
  不套 10_enable_susfs_for_ksu.patch，不加 sucompat 手動 hook。git apply 失敗才用 patch -p1 -F3；再失敗就停下列 .rej。
  v2.4.0 bug：ENABLE_LOG=n 時 fs/susfs.c 的 #else 少了 SUSFS_LOGI_RL / SUSFS_LOGE_RL 空巨集，build.sh 自動補（上游修好就跳過）。
- component3：https://github.com/vc-teahouse/Baseband-guard（2026-11-28 main 48d9fdea），clone 到 Baseband-guard/，`sh Baseband-guard/setup.sh <commit>`。
  baseband_guard 要加在 CONFIG_LSM 結尾，編譯紀錄要出現「Baseband_guard was found in CONFIG_LSM」。setup.sh 需要 gawk。
  6.6 走標準 LSM blob，不改 SELinux 結構體。只限制 su/ksu/magisk 域啟動的程式，LOS OTA（update_engine）不受影響。
  放行分區：boot、init_boot、vendor_boot、dtbo、userdata、metadata、misc、vbmeta、recovery。

## component1 版本選擇規則（2026-11-28 實測）
- 自架站 https://git.zako.shirkneko.top:20004/shirkneko/SukiSU 可從使用者電腦連線（約 2 秒），但 Actions 不直接連：
  一律由 scripts/sync_components.sh 鏡像到本專案的 mirror/c1/* 分支（builtin、builtin-old、main）。build.sh 只抓這組分支並去掉前綴，
  所以 KernelSU/ 裡看到的是 origin/builtin、origin/main，本地 main = mirror/c1/main。
- 自架站分支（2026-11-28）：
  - main b7e3fdd5（4112 commit）：LKM 線，kernel/Kconfig 沒有 KSU_SUSFS。tag v3.0.0-r1 = 39feda0c（11-21，4062 commit）在 main 上 → 不能用。
  - builtin caa5113e（11-28）：其實是 GitHub 鏡像 builtin-new 那條線的延續（setup.sh 的 clone 網址還寫 builtin-new），
    11-28 進了 20 多個重構 commit（kbuild 拆到 kernel/kbuild-config/*.mk、sepolicy 重寫、KPM 3.10…）。
    有 KSU_SUSFS、KSU_SUSFS_INLINE_HOOK（預設 y，SUSFS 時唯一支援的 hook）、KSU_LSM_SECURITY_HOOKS 等選項。UAPI=6（uapi/supercall.h 的 #define）。
    **使用者選定第一版用這個。**
  - builtin-old adf6e86d（11-21）：kernel/ 內容和 GitHub 鏡像 builtin 4bec532 相同，只差 Makefile 版本號算法指向自架站。UAPI=6。當備援。
- GitHub 鏡像 https://github.com/SukiSU-Nova/SukiSU-Nova（只當自架站連不上時的備援）：builtin 4bec532、builtin-new 5a3ec414、main 1439545，
  歷史和自架站不同（commit hash 都不一樣），版本號公式是 30000 + main commit 數 − 4001。
- 選版優先順序：自架站有 SUSFS 整合的 builtin tag → 自架站 builtin 最新 → GitHub 鏡像 builtin 最新。
  不管哪個，UAPI 必須等於 MANAGER_UAPI（預設 6），不符就失敗並告訴使用者。
- 判斷相容看 UAPI（Natives.kt：kernelUAPIVersion == managerUAPIVersion），不是版本號。
  HomeUiState.isVersionMismatch 還會比版本號，但只有在開了版本偽裝時才顯示警告。
- 版本號：管理器 = 30000 + `git rev-list --count HEAD` + 996。使用者的管理器 v3.0.0-r1（35100-6）= 自架站 main 上第 4104 個 commit eeeb52ea（11-25），
  是 CI 在 main 上編的，版本名稱沿用最近的 tag。
  內核端（自架站版）= 30000 + main commit 數 + 996；先查自架站 Gitea API（沒有逾時設定 → Actions 卡住的原因），失敗才看本地 main。
  build.sh 用 curl shim 擋掉對自架站的連線，所以一律用本地 main 的 commit 數；鏡像的 main 停在 eeeb52ea → 內核顯示 35100，和管理器一致。
  換管理器時：`MANAGER_VERSION=<新版本號> scripts/sync_components.sh`，腳本會在 main 上找出對應的 commit。
- CONFIG_KSU_FEATURE_ADBROOT 預設 y，執行時預設關，保留。

## 設定
- 產生方式照 LOS vendor/lineage/build/tasks/kernel.mk：gki_defconfig → olddefconfig → merge_config.sh -m 依序合併
  vendor/sun_perf.config、vendor/oplus/sun_perf.config、configs/op13.config（、bbg、kpm、net-extras、bbrv3，以及由原版 CONFIG_CMDLINE 加上追加參數產生的 cmdline fragment），每合一個就 olddefconfig。
- LOS 原版：LTO_NONE、AutoFDO 沒開、TCP cubic、ZRAM 預設 lzo-rle、HZ=250、LOCALVERSION="-4k" + LOCALVERSION_AUTO=y。
- 改 LOCALVERSION 不影響 KMI（MODVERSIONS=y，只比 CRC）。
- CONFIG_CMDLINE 是 EXTEND 模式，內建 cgroup_disable=pressure、kvm-arm.mode=protected 等，不要刪。
- TMPFS_XATTR 對應的 shmem xattrs 欄位本來就存在，開啟不影響 KMI。
- gki_defconfig 開了 DEBUG_INFO_BTF + DWARF5 → 編譯環境一定要有 pahole ≥ 1.21（Actions 裝 dwarves）。
  沒有 pahole 時 Kconfig 會悄悄關掉 BTF / BTF_MODULES，struct module 跟 LOS 不同，但兩邊都在同一環境編所以 KMI 比對抓不到。build.sh 會檢查 DEBUG_INFO_BTF=y。
- build.sh 會用乾淨樹產生原版 .config 和我們的比對，只允許元件、LTO/AutoFDO、LOCALVERSION、TCP 預設、TMPFS_XATTR/POSIX_ACL、CMDLINE 變動；
  其他差異讓流程失敗（報告在 build-report/config-diff.txt）。

## 編譯器
- 預設 AOSP Clang r596125（Clang 22.0.2，android17-release；LOS 官方內核和手機上的模組都用這個，2026-11-29 改用）。
  workflow 的 clang_version 可切回 r563880c（Clang 21，android16-qpr2-release）。不要用 ZyCromerZ Clang。
  AOSP main-kernel 另有 r614150（Clang 23）、r639965（Clang 24）：開發版，不用。
- make：ARCH=arm64 LLVM=1 LLVM_IAS=1 LOCALVERSION=，只編 Image。
- AutoFDO：CLANG_AUTOFDO_PROFILE=<內核絕對路徑>/android/gki/aarch64/afdo/kernel.afdo + CONFIG_AUTOFDO_CLANG=y。
- 驗證：kernel/sched/.core.o.cmd 要有 -fprofile-sample-use 和 -flto=thin。
- ThinLTO 平行數（2026-12-04）：lld 預設只用實體核心數，build.sh 用 $SHIM/ld-jobs 包裝 ld.lld 加 --thinlto-jobs=$(nproc)（輸出和平行數無關）。
- ccache（USE_CCACHE；workflow use_cache 預設開，排程也開）：$SHIM/cc-cache 包裝 clang（kmake 傳 CC=）。
  - 原始檔含 .incbin 的（configs.c、system_certificates.S、vdso…）不走 ccache：被嵌入的檔案不在雜湊裡。
  - 不用 ThinLTO 快取：upstream 2e083ef23431 就是因為同一個原因拿掉的。
  - CCACHE_EXTRAFILES = AutoFDO profile；compiler_check = Clang 版本字串；原版內核（KMI 比對）不走 ccache。
  - 設定變動會改到 autoconf.h，direct 模式失效，但 ccache 會改比對前處理後的內容，所以只有真的用到那個選項的檔案才未命中
    （實測：只改 CMDLINE 的 RCU lazy 版未命中 8 個；四個省電補丁未命中 12 個）。換編譯器、AutoFDO profile 或 CPU_FLAG 才會全部重編。
  - 未命中超過 300 個檔案才存新的快取（key ccache-v1-<clang>-<run_id>，用前綴還原最新一份）。
  - 實測耗時（2026-12-04，2 核）：沒有快取 74.5 分鐘（主要內核 42.5 + 原版 27.9）；兩份快取都命中 17.5～19 分鐘（主要內核 13～15）。

## 模組簽章
- 刪除 android/abi_gki_protected_exports_*（自編 Image 的簽章金鑰不同，system_dlkm 模組會被當成未簽章；清單 512 個符號含 bluetooth.ko 的 bt_*）。
- LOS 用 make 編，KMI 白名單是空的，刪檔就夠了。

## KMI 比對
- KMI_CHECK=1：另外 clone 乾淨內核（KERNEL_REPO 是 LOS 時預設用同一個 commit，否則 lineage-24.0），旁邊一樣放 sm8750-modules，
  用原版設定、同一編譯器編 Image，比對兩份 vmlinux.symvers。
- 輸出 kmi-crc-changed.txt、kmi-missing.txt、kmi-added.txt、kmi-summary.txt（build-report，不進刷機包）。
- CRC 變動或符號不見 → 失敗；新增只有 sukisu_* 視為正常（目前 component1 匯出 4 個：sukisu_compact_find_symbol、sukisu_super_access、
  sukisu_super_container_of、sukisu_super_find_struct）。
- 先前實測（GitHub 鏡像 builtin 4bec532 + v2.4.0 + component3 on 6.6.144）：16,717 個符號 CRC 一致、多 4 個 sukisu_*；2 核約 17 分鐘、Image 約 32 MB。
  換成自架站 builtin caa5113e 後要重新驗證。
- 原版比對資料快取（2026-12-04）：原版的 vmlinux.symvers 與結構體佈局（layout_check.py dump 成 layout.json）
  只取決於原版 / modules commit、編譯器、pahole 版本、gen_config 與 kmake 的內容、layout_check.py 和結構清單，key 是這些的組合。
  存在 .cache/kmi-base/<key>/（最多留 3 組），Actions cache key kmi-base-v1-<key>，用前綴還原最新一份；命中就不重編原版（省約 28 分鐘）。
  txt 的 kmi_base=cache / built / skipped。

## AnyKernel3
- 從 https://github.com/osm0sis/AnyKernel3 只取 tools、META-INF、LICENSE，加 anykernel/anykernel.sh 和 Image；zip 裡不能有 README 或帶元件名稱的檔案。
  （tools/magiskboot 是 AnyKernel3 的打包工具，不是元件，必須保留。）
- BLOCK=boot、IS_SLOT_DEVICE=1、split_boot + flash_boot、do.modules=0、do.systemless=0、do.devicecheck=1。
- AK3 master 與 arm64-tools 的 commit 記在 versions.lock（anykernel=、anykernel_tools=），USE_LOCK 時照用；txt 也會記 anykernel=。
- device.name：dodge、OP5D0DL1、OP5D55L1（2026-11-24 LOS nightly 的 getprop：ro.product.device=ro.build.product=OP5D0DL1、
  ro.product.vendor.device=OP5D55L1）。recovery 下的屬性值還沒驗證，等使用者貼結果再補。

## 常用指令
```bash
scripts/sync_components.sh                                   # 同步 component1 鏡像（main 停在 35100）
MANAGER_VERSION=35200 scripts/sync_components.sh             # 換管理器
SYNC_C2=1 scripts/sync_components.sh                         # 連 component2 一起鏡像
gh workflow run build.yml -f kernel_ref=lineage-24.0 -f c1_ref=builtin -f kmi_check=true
gh workflow run build.yml -f use_lock=true                   # 用已知正常的組合（commit + 編譯選項都照 lock）
gh workflow run build.yml ... -f power_patches=s2idle        # 加省電補丁（實機一次只開一個）
scripts/release_run.sh <run-id>                              # 實機確認正常的版本存成私人 Release（artifact 會過期）
gh run list --workflow build.yml -L 5
gh run watch <run-id> --exit-status
gh run view <run-id> --log-failed
gh run download <run-id> -D out/run-<run-id>
```

## 後續階段規則（等使用者確認第一版能開機後才做）
### A. 升級到 6.6.163 LTS
- ACK https://android.googlesource.com/kernel/common android15-6.6-lts（6.6.163）。和 LOS 24 共同祖先：2026-11-02 的 6.6.144（33f64c1712cc）。
- 在私人 fork（中性命名，如 minatooplus13-kernel）開 lineage-24.0-lts，抓完整歷史後 merge。預期 34 個程式檔衝突：
  - 高通驅動（clk-rcg2、qcom-cpufreq-hw、thermal/qcom/tsens、ufs-qcom、soc/qcom/ice、qcom_scm、qcom_scm-smc、rpmh-rsc、icc-rpm、bam_dma、
    remoteproc、rpmsg glink、slimbus、qrtr/mhi）：以 LOS 為主，只補上游修正；拿不準保留 LOS 並告訴使用者
  - fs/f2fs/segment.c 仔細合
  - arm64 el2_setup.h、tools/sysreg、i2c-core-base、kernel/events/core、dma/swiotlb、virtio_mmio、fbcon、coresight、ip_gre：正常合併
  - btmtk、team_core、nfsd、xfs、Documentation：選任一邊
  - 衝突一個一個跟使用者確認
- 合完 component2 的 namespace.c、stat.c 需要 fuzz（上游多了 MNT_UMOUNT、STATX_ATTR_VERITY），要人工確認。
- `KERNEL_REPO=<fork> KERNEL_REF=lineage-24.0-lts KMI_CHECK=1 KMI_BASE_REF=lineage-24.0`，KMI 必須一致。
- 先編一版不加三個元件的純內核給使用者測，再加回去。LOS 自己 merge LTS 後改回直接用 LOS 分支。
- 進度（2026-11-29）：合併在本機 bare repo `D:\claudeagant\oplus13\lts-merge\kernel.git`（分支 lineage-24.0-lts，完整歷史；用 git merge-tree，不展開工作目錄，因為 Windows 不分大小寫且有 aux.c）。
  推到本專案 repo 的 `kernel/lineage-24.0-lts` 是只有樹、沒有歷史的快照 commit（完整歷史超過 GitHub 2 GB 推送上限）。編譯：`-f kernel_repo=self -f kernel_ref=kernel/lineage-24.0-lts -f components=false`。
  實際衝突 36 個：Documentation bindings（保留 LOS 符號連結）、19 個 =m 高通驅動（保留 LOS）、kernel/dma/swiotlb.c（採上游 vaddr 參數，NONLINEAR 呼叫改傳 tlb）。
  android15-6.6-lts 不保證 KMI：70 CRC 變動、18 移除。scripts/kmi_scan.py 掃 992 個手機模組，只有 __tty_port_tty_hangup 被用到（cdc_acm、usbserial、rfcomm）→ 在 tty_port.c 補回相容匯出（同原型、同 CRC）；
  其餘 165 個（含新增）列在 configs/kmi-verified.txt，KMI 比對只放行清單內的。LOS 更新模組或換 base 後要重跑 kmi_scan.py。
- 2026-12-04 從 ACK android15-6.6 挑進上游修正（cherry-pick，內容和 ACK 逐字相同，patch-id 一致）：
  android_f_accessory ×5（12-01 的 UAF 等修正）、fuse-bpf ×2、vmscan ×2（cgroup 漸進式走訪、重試時重設 priority）、
  kvmalloc 快速路徑、pm_wq WQ_UNBOUND。歷史分支 lineage-24.0-lts = 5eefcfc7a345，推上去的快照 ee750d7（父 commit 4aaf7bc3）。
  erofs LZ4 rolling（3fbfba0b884f）、scsi MODE SENSE（33e76063c7f9）已經跟著 6.6.163 進來。
  vmscan 修正在 struct scan_control 中間加了一個位元欄位：LOS sm8750-modules（95464088）完全沒用到 scan_control 或相關 vendor hook。
  之後 LOS 合併含這些修正的 ASB 時，合併會自動對上（內容相同）。
### B. 選用功能（各自開關、預設關、一次只開一個、每項都跑 KMI_CHECK）
RCU lazy（開機參數，ENABLE_RCU_LAZY）、BBRv3（WildKernels/kernel_patches android15-6.6 backport）、
省電小補丁（WildKernels/kernel_patches/common：avoid_extra_s2idle_wake_attempts、minimise_wakeup_time、add_limitation_scaling_min_freq、
disable_cache_hot_buddy）、Re-Kernel（優先用模組載入，不編進內核）。ADIOS 先不做。
- RCU lazy：使用者 2026-12-04 決定不用（怕騎車時導航、測速 App 受影響）。正式版、排程、versions.lock 都維持 rcu_lazy=0，
  不要再提議開啟；workflow 的 enable_rcu_lazy 選項保留但不使用。測試版 run 47317437035（20261204-1854）不刷。
- BBRv3（2026-11-29，使用者同意在這一項破例規則 11）：patches/bbrv3/0001-bbrv3-android15-6.6.163.patch
  = WildKernels（fatalcoder524）android15-6.6 KABI 版，改成適用 6.6.163（Kconfig 上下文、tcp_ack 第一個 TLP 呼叫點補 &rs、去掉一個註解錯字 hunk），
  另補 bbr3_cwnd_event 的 NULL 檢查（bbr3_init 的 GFP_ATOMIC kmalloc 失敗時會 panic）。原補丁用 __GENKSYMS__ 包結構體修改，
  所以加了 scripts/layout_check.py：用 pahole 讀兩份 vmlinux 的 BTF，sock/sk_buff/inet_connection_sock/tcp_sock/tcp_skb_cb/
  tcp_congestion_ops/inet_sock/tcp_request_sock 每個原版欄位都要有相同位移與大小、總大小相同，否則失敗（報告 layout-check.txt）。
  rate_sample（72→88）、tcp_bbr_info（20→52）尾端變大，只報告。sm8750-modules 原始碼搜不到 first_tx_mstamp / delivered_mstamp。
  2026-12-04 起嚴格清單的結構不一致一律失敗（以前沒開 BBRv3 時只警告）。
  2026-12-04 修正 tcp_rate.c（tcp_skb_cb 的 tx.first_tx_mstamp / delivered_mstamp 縮成 u32 的後續）：tcp_rate_gen 的 ack_us 改用
  tcp_stamp32_us_delta（prior_mstamp 來自 32 位元值；原寫法靠 u32 回傳值截斷剛好算對，但負值不會被夾成 0）；
  tcp_rate_skb_sent 在 32 位元的 delivered_mstamp 剛好是 0 時改成 1（0 是「已經送達、不再取樣」的記號，每 71.6 分鐘會碰到一次 1 µs 的窗口）。
  開關：workflow enable_bbrv3（預設關），configs/bbrv3.config：TCP_CONG_BBR3=y、預設 bbr3（bbr v1 保留）。
- 2026-11-29 加入（各自開關、預設關）：CPU_FLAG（workflow cpu_tune，預設 -mcpu=oryon-1；WildKernels 的 sm8750/sm8850 版本也用 -mcpu=oryon-1，
  實機開機實績多，所以從 -mtune 改成 -mcpu；可選 mtune-oryon-1 或 none）、
  ENABLE_KPM（CONFIG_KPM=y；這版 component1 的 KPM 只是 KernelPatch 橋接，要用管理器刷 AnyKernel3 zip 並勾「KPM 修補」把 kpimg 打進 Image；
  6.6 的 kallsyms_lookup_name 已會去掉 .llvm. 後綴，不需要 davinci 那個 kallsyms 補丁）、ENABLE_NET_EXTRAS（CAKE + XT_TARGET_HL/TTL）、
  ENABLE_WQ_POWER_EFFICIENT（開機參數）。page-cluster 已是 0（LOS 設定）不用做。
  LZ4 1.9.4（davinci 版本把 LZ4_MEMORY_USAGE 改 10、改 LZ4_stream_t）不做：/vendor、/odm、/vendor_dlkm、/system_dlkm 是 erofs，
  讀取時用同一個 lib/lz4 解壓，出錯會讓系統分區讀不出來，收益只有 zram 小幅加速。
- 2026-11-29 component1 builtin 同步到 57f6030c（caa5113e 之後 3 個 commit：sepolicy 修補要求 LOAD_POLICY 權限的安全修正、
  selinux_hide 非匯出符號修正、KPM 預設 y），UAPI 仍是 6，main 仍停在 eeeb52ea（35100）。
  57f6030c 的 a73ac1b4 在 6.6 編譯失敗：compat.mk 用 security.h 有沒有 "struct selinux_state " 判斷 avc_has_perm 要不要帶 &selinux_state，
  但 6.4+ 拿掉參數、結構還在 → 誤判。build.sh 在 setup.sh 之後把判斷改成看 avc.h 的 avc_has_perm 原型（使用者 2026-11-29 同意，上游修好自動略過）。
- 2026-11-29 審查與修正：
  - 合併檢查：LOS 與 LTS 都改過、自動合併的 112 個檔案，沒有重複套用的程式碼；只有 el2_setup.h、i2c-core-base.c 等 6 個檔案的
    LOS 新增行不見，都是 LTS 帶來同一修正的較新版本取代（el2 的 E2H 偵測、i2c 註冊錯誤路徑），屬正常。
  - kernel/lineage-24.0-lts 加兩個上游修正（UPSTREAM，cherry-pick）：028f3d0168f8（icc debugfs devm_kstrdup/kfree 不一致）、
    493daf5bf2b9（icc debugfs 改用自己的讀寫函式）→ 消除 debugfs_create_str 的開機 WARNING。
  - BBRv3：bbr3_main 在私有狀態配置失敗時先重試 bbr3_init，再失敗改用 tcp_reno_cong_avoid，不會卡在初始 cwnd；kmalloc 加 __GFP_NOWARN。
  - 排程改編正式組合（本專案 LTS 分支 + 全部功能，KMI 基準 LOS lineage-24.0），key 含 LTS/LOS/三元件與腳本設定雜湊
    （2026-12-04 補上 sm8750-modules 和 component1 main：main 的 commit 數決定版本號）。
  - anykernel.sh：do.cleanuponabort=1（中止時清掉暫存檔，避免 recovery 殘留狀態）。
- 手動觸發的 run 各自一個 concurrency group，可以同時編好幾版；排程只保留最新一次。
- 2026-12-04 編譯流程：Actions checkout v7 / cache v6 / upload-artifact v7；job 上限 150 分鐘；
  artifact 保留：排程 14 天、手動 90 天、編譯報告 30 天（正式版用 release_run.sh 存成 Release）；ls-remote / fetch 失敗會重試。
- 省電補丁（2026-12-04，patches/power，WildKernels common 改寫成適用 6.6.163；workflow power_patches 逗號分隔，預設空白、排程不加；
  實機一次只開一個比較；txt 記 power_patches=）：
  - s2idle = avoid_extra_s2idle_wake_attempts：同一次休眠只呼叫一次 s2idle_wake。
  - alarmtimer = minimise_wakeup_time：鬧鐘 2 秒內到期而中止休眠時，只保持喚醒到鬧鐘觸發。
    改成限制在 1 ms ~ 2 s：原補丁在鬧鐘已到期（min ≤ -2 ms）時會變成超長逾時，讓手機一直不休眠。
  - minfreq_limit = add_limitation_scaling_min_freq + re_write 合併：新增 policyX/scaling_min_freq_limit，限制最低頻率的上限。
    加了鎖、寫入後立即生效；預設不限制，沒寫入數值就沒有作用（不改頻率表，符合規則 1）。
  - cache_hot_buddy = disable_cache_hot_buddy：6.6 EEVDF 沒開 NEXT_BUDDY，效果很小。
### C. 執行階段模組（和內核分開，中性命名）
ZRAM 改 lz4：zram 是 LOS 模組，大小 RAM 75%、上限 6 GB，由 init.kernel.post_boot-memory.sh 設定。
需 swapoff → reset → comp_algorithm → disksize → mkswap → swapon，時機在 LOS 腳本之後。先跟使用者討論。
### D. 每次更新
- LOS OTA 會覆蓋 boot：從新的 /proc/version 抓 -g 後面的 hash 當 KERNEL_REF，在 Actions 重編、跑 KMI_CHECK，確認能開機後更新 versions.lock，
  並用 scripts/release_run.sh <run-id> 存成 Release。
- versions.lock（2026-12-02 verified=yes）= 8-正式版（6.6.163，run 46253916717）。base 在本專案 kernel/lineage-24.0-lts，
  所以 lock 多一個 base_repo= 鍵，USE_LOCK 時 build.sh 用它取代 KERNEL_REPO。這個分支不要 force-push 蓋掉 4aaf7bc3，否則 lock 抓不到。
  2026-12-04 起 lock 也記編譯選項（鍵名同 txt：compiler、cpu_flag、bbrv3、kpm、net_extras、wq_power_efficient、rcu_lazy、
  component3_enabled、power_patches；none = 空白）。scripts/lib.sh 的 lock_options 把它們轉成環境變數，workflow（下載 Clang 之前）
  和 build.sh（編譯器設定之前）都用它，USE_LOCK 時取代手動選項並強制 COMPONENTS=1；只寫一部分或格式不對會失敗，
  完全沒寫（舊格式）時沿用手動選項並警告。KMI 比對、ccache、Release 仍照手動選。
- 管理器更新：先 sync_components.sh 同步對應的 component1，確認 UAPI 一致再編。

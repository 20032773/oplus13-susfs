# minatooplus13

一加 13（dodge）LineageOS 24 用的內核編譯專案。在 GitHub Actions 上編譯，產出只替換 boot 分區內核的 AnyKernel3 刷機包。

- 內核：LOS 官方 6.6 內核原始碼 + 三個元件（component1、component2、component3）
- 最佳化：ThinLTO + AutoFDO（AOSP Clang r596125 = Clang 22.0.2，和 LOS 官方內核同一版；可選 r563880c）
- 不改 KMI：每次編譯都和原版內核比對 vmlinux.symvers，CRC 有變動就不出包
- 刷機包只寫 boot，不碰其他分區

## 目錄

| 路徑 | 用途 |
| --- | --- |
| `scripts/build.sh` | 編譯腳本（Actions 與 Linux 本機皆可執行） |
| `scripts/sync_components.sh` | 在自己電腦上把元件同步到私人鏡像 repo |
| `scripts/extract_boot.sh` | 從 LOS 刷機包解出原版 boot.img（救磚用） |
| `scripts/lib.sh` | 共用函式 |
| `configs/op13.config` | 主要設定 fragment |
| `configs/bbg.config` | component3 的設定 |
| `configs/bbrv3.config`、`patches/bbrv3/` | BBRv3（選用） |
| `configs/kpm.config` | KPM（選用） |
| `configs/net-extras.config` | CAKE qdisc + TTL/HL 改寫（選用） |
| `configs/kmi-verified.txt` | 已驗證不影響手機模組的 KMI 變動 |
| `scripts/kmi_scan.py` | 掃描模組引用的符號 |
| `scripts/layout_check.py` | 用 BTF 比對結構體佈局 |
| `anykernel/anykernel.sh` | 刷機腳本 |
| `versions.lock` | 已知正常的版本組合 |

## 第一次設定

元件鏡像放在本專案 repo 的 `mirror/c1/*`（以及選用的 `mirror/c2/*`）分支，Actions 用內建的 `GITHUB_TOKEN` 就讀得到，**不需要另外建 token**。
執行一次 `scripts/sync_components.sh`（見下方）就可以開始編譯。

選用的 repo variables（不設就用預設值）：

| 變數 | 預設 | 說明 |
| --- | --- | --- |
| `KBUILD_BUILD_USER` | `minato` | /proc/version 的 user |
| `KBUILD_BUILD_HOST` | `minatooplus13` | /proc/version 的 host |
| `BUILD_TZ` | `Asia/Taipei` | 檔名日期的時區 |
| `MANAGER_UAPI` | `6` | 管理器的 UAPI 版本 |
| `KERNEL_REPO` | LOS 官方內核 | 改用自己的內核 fork 時設定 |
| `MODULES_REF` | `lineage-24.0` | modules 的 ref |
| `C1_REPO` | 本專案 repo | component1 鏡像所在的 repo（改用獨立私人 repo 時要另外設 `MIRROR_TOKEN` secret，並把 `C1_PREFIX` 設成 `none`） |
| `C1_PREFIX` | `mirror/c1/` | component1 鏡像分支的前綴 |
| `C2_REPO` | 上游 | Actions 抓不到上游時：`SYNC_C2=1` 同步後，改成本專案 repo 網址 |
| `C2_PREFIX` | 空白 | 搭配上一項設成 `mirror/c2/` |
| `KMI_BASE_REPO` | LOS 官方內核 | KMI 比對用的原版內核 |

設定方式：`gh variable set KBUILD_BUILD_USER -b 你的名字 -R <帳號>/minatooplus13`

## 同步元件

Actions 不直接連 component1 的自架站，改從本專案的 `mirror/c1/*` 分支抓。在自己電腦上（Git Bash）執行：

```bash
scripts/sync_components.sh                         # 同步預設分支，main 停在管理器 35100 對應的 commit
MANAGER_VERSION=35200 scripts/sync_components.sh   # 換新版管理器後，依新版本號重新對齊
C1_MAIN_REF=<commit> scripts/sync_components.sh    # 直接指定 main 要停在哪個 commit
MANAGER_VERSION= scripts/sync_components.sh        # main 跟最新
SYNC_C2=1 scripts/sync_components.sh               # 連 component2 一起鏡像
```

腳本推送前會檢查：UAPI 版本等於 `MANAGER_UAPI`、有整合 component2 的設定選項。最後印出同步的 ref、commit、UAPI 和推算的版本號。
版本號只是顯示用，相不相容看的是 UAPI。

## 在 Actions 上編譯

```bash
gh workflow run build.yml -R <帳號>/minatooplus13                    # 全部用預設值
gh workflow run build.yml -R <帳號>/minatooplus13 -f use_lock=true   # 用 versions.lock 的已知正常組合（commit 和編譯選項都照 lock）
gh workflow run build.yml -R <帳號>/minatooplus13 -f kernel_ref=<LOS 的 12 碼 hash>
gh run list -R <帳號>/minatooplus13 --workflow build.yml -L 5
gh run watch <run-id> -R <帳號>/minatooplus13 --exit-status
gh run view <run-id> -R <帳號>/minatooplus13 --log-failed
gh run download <run-id> -R <帳號>/minatooplus13 -D out/run-<run-id>
```

### 手動觸發的選項

| 選項 | 預設 | 說明 |
| --- | --- | --- |
| `kernel_ref` | `lineage-24.0` | 分支、tag、完整或 12 碼縮寫 commit（`cat /proc/version` 裡 `-g` 後面那段） |
| `c1_ref` | `builtin` | component1 鏡像分支名稱（不含 `mirror/c1/` 前綴）或 commit |
| `c2_ref` | `gki-android15-6.6` | component2 的 ref |
| `c3_ref` | `main` | component3 的 ref |
| `kmi_check` | 開 | KMI 比對（另外編一份原版內核） |
| `kmi_base_ref` | 自動 | 原版內核 ref；自動 = base 是 LOS 時用同一個 commit，否則 `lineage-24.0` |
| `use_lock` | 關 | 改用 `versions.lock` 的 commit 和編譯選項（編譯器、CPU 最佳化、BBRv3、KPM、網路功能、省電選項、component3）；KMI 比對、ccache、Release 仍照這裡選 |
| `enable_bbg` | 開 | 啟用 component3 |
| `kernel_repo` | 空白 | base repo；`self` = 本專案的分支（例如 `kernel/lineage-24.0-lts`） |
| `components` | 開 | 關 = 不加三個元件的純內核 |
| `clang_version` | `r596125` | 編譯器（Clang 22）；可選 `r563880c`（Clang 21） |
| `enable_bbrv3` | 關 | BBRv3，預設擁塞控制改 `bbr3` |
| `cpu_tune` | `mcpu-oryon-1` | `-mcpu=oryon-1`（指令集 + 排程）；也可選 `mtune-oryon-1` 或 `none` |
| `enable_kpm` | 關 | KPM；刷機時要用管理器刷 zip 並勾選 KPM 修補 |
| `enable_net_extras` | 關 | CAKE qdisc + iptables TTL/HL |
| `enable_wq_power_efficient` | 關 | 開機參數 `workqueue.power_efficient=1` |
| `enable_rcu_lazy` | 關 | 開機參數 `rcu_nocbs=all rcutree.enable_rcu_lazy=1` |
| `create_release` | 關 | 另外建立私人 Release |

### 排程

每天檢查一次 base、component1 鏡像、component2 有沒有新 commit；同一組編過就跳過（紀錄存在 Actions cache，7 天沒用到會被清掉，之後會再編一次）。

### 產出

- artifact `minatooplus13-<版本>-<日期>`：刷機包 zip、同名 `.config`、同名版本資訊 `.txt`
- artifact `minatooplus13-build-report`：`build.log`、`config-diff.txt`、KMI 清單（`kmi-crc-changed.txt`、`kmi-missing.txt`、`kmi-added.txt`、`kmi-summary.txt`）

### 編譯流程會自動檢查

- UAPI 版本和管理器一致
- 關鍵選項有生效：ThinLTO、AutoFDO、元件、HZ=250、CFI、MODVERSIONS、預設 TCP bbr、LOCALVERSION
- 設定和原版的差異只在允許範圍內（除錯選項、HZ 等一律不能變）
- ThinLTO 和 AutoFDO 真的有套用到編譯參數
- `uname -r` 剛好是 `<版本>-minatooplus13`
- KMI：CRC 沒有變動、沒有符號不見
- 命名：uname、user@host、刷機包檔名、kernel.string、版本資訊都只含中性名稱

## 刷機前

先在手機上跑（具管理員權限的 shell）並保存結果：

```bash
cat /proc/version
getprop ro.product.device; getprop ro.build.product; getprop ro.product.vendor.device
zcat /proc/config.gz > /sdcard/los-config.txt
```

也先準備好原版 boot.img（救磚用）：

```bash
scripts/extract_boot.sh <LOS 刷機包.zip 或 payload.bin>
```

## 刷機

擇一：

- Kernel Flasher（已取得管理員權限的狀態下）：選刷機包，刷到目前的 slot
- Recovery：用 recovery 刷 zip（ADB sideload 或從儲存空間選檔）

刷機包只會寫入目前 slot 的 boot 分區。

## 救磚

開機失敗、跳到 recovery 問要不要恢復原廠時**不要按**。改進 fastboot：

```
fastboot flash boot boot.img
```

（boot.img 是 `extract_boot.sh` 解出來、和手機上 LOS 版本相同的原版 boot。）

## 刷完的檢查清單

- [ ] 開機、Wi-Fi、行動網路、通話、相機、指紋、藍牙、充電、NFC
- [ ] 自己移植的震動模組、AudioX 音效、亮度/HDR 模組正常
- [ ] `uname -r` 剛好是 `<版本>-minatooplus13`
- [ ] `cat /proc/swaps` 有 zram
- [ ] `dmesg | grep -iE "disagrees about version|exports protected symbol|Unknown symbol|baseband_guard: deny"` 沒有異常
- [ ] 管理器顯示內核正常、功能完整，看得到 component2 版本
- [ ] 用 1–2 天，觀察待機耗電和溫度

確認都正常後，把這次的版本資訊 txt 裡的 commit、`anykernel` / `anykernel_tools` 和編譯選項（`compiler`、`cpu_flag`、`bbrv3`、`kpm`、`net_extras`、`wq_power_efficient`、`rcu_lazy`、`component3_enabled`、`power_patches`）填進 `versions.lock`，並把 `verified` 改成 `yes`。

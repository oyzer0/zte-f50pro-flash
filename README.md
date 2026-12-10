# 中兴 F50 Pro（MU3356 / B28）— root、UFI-TOOLS 高级后台、OpenWrt 虚拟机

一台跑 `F50ProV1.0.0B28` 的中兴 F50 Pro 随身 5G 路由器，在 macOS 上通过展锐
BootROM 完成 root、装上 UFI-TOOLS 增强后台，并可选地在 Android 虚拟化框架
（AVF）里跑一台 **OpenWrt 25.12.5 虚拟机**。

同时也打包成了 agent skill，见 `SKILL.md`。

> English version: [README.en.md](README.en.md)

## 适用范围

**包含：** 分区备份、BootROM 刷写、关闭 AVB 校验、Magisk root、补全 Magisk
运行环境、安装 UFI-TOOLS、救砖、部署 OpenWrt 虚拟机。

**不包含：** 代理、透明网关、流量分流配置。把 OpenWrt 作为**客户机**跑起来是
本文档的范围；把它变成其他设备的网关属于部署之上的网络设计，需要单独规划，
因此有意不放在这里。

## 为什么还要再写一份

广为流传的 `zte-f50pro-b28-root` 教程只在**某一台** B28 上验证过，和很多机器
对不上。照抄会撞三个坑：

1. **它假设活动槽是 `b`。** 很多机器实际跑 **slot a**，而 `init_boot_b`、
   `boot_b`、`vendor_boot_b`、`dtb_b` 虽然存在但**全是零字节**。照教程刷
   `init_boot_b` 等于写进一个空壳，bootloader 试一下、失败、回滚 —— 现象看起来
   就像"刷了没反应"。
2. **它说不用管 AVB。** 实际上 `init_boot` 里的 vbmeta 被顶层 vbmeta 的 chain
   描述符钉死了公钥，所以**任何** ramdisk 改动都会破坏签名。重算 hash 描述符
   没用（签名覆盖的就是它），重签又需要厂商私钥。
3. **它没有修 root 授权脚本。** 社区版的 `start_adbip.sh` 用
   `/product/bin/magisk` 去预置 Magisk 策略，而这个路径在 B28 上**不存在** ——
   于是 `su` 永远被拒。

真正的突破口是 `spd_dump` 的离线工具 `dis_avb_ex`：**用设备自己 dump 出来的
分区**派生一份免校验 TrustOS，刷进去，然后才动 `init_boot`。

## 仓库内容

```
SKILL.md                        给 agent 的刷写流程（也可以直接人读）
scripts/
  build-spd_dump.sh             为 macOS 26 编译 spd_dump（官方那个要 27）
  spd_dump_macos_arm64          预编译，macOS 26 / Apple 芯片
  make-noavb-trustos.sh         用 dis_avb_ex 派生免校验 TrustOS
  fix-init-boot.py              修 /product/bin/magisk -> /debug_ramdisk/magisk
  flash.sh                      刷写助手 + 软重启进 BootROM 的方法
  zte-login.py                  后台登录（正确的哈希与请求头），支持 --reboot
  avbtool.py                    AOSP avbtool，已移植到 Python 3
  deploy-openwrt.sh             部署 OpenWrt 虚拟机，带 preflight 闸门
  sha256_extract.js             设备原始的 SHA256（大写 hex），排查用
references/
  b28-findings.md               全部实测数据：结构、偏移、哈希、四种失败模式
  openwrt-vm.md                 OpenWrt 虚拟机部署、vm.conf、密码找回
  troubleshooting.md            症状 -> 原因 -> 动作
```

## 环境要求

- macOS + Apple 芯片（工具链是 darwin/arm64；Linux 需自行编译上游 `spd_dump`
  并替换脚本里的 `ifconfig` 用法）
- `brew install libusb libxml2 lz4 xz`
- `python3`（辅助脚本）和 `node`（仅 SHA256 调试工具需要）
- `adb`：`brew install android-platform-tools` 或用自带的
- 可选：对应版本的 Magisk APK（取那 11 个环境文件）和 UFI-TOOLS APK。
  这两样**不随仓库分发**。

## 快速开始

```bash
# 0. 编译刷机工具
./scripts/build-spd_dump.sh

# 1. 完整备份 —— 千万别跳过，这是唯一的后悔药
./spd_dump_macos_arm64 --wait 300 --kick --verbose 1 \
  path "$PWD/backup" partition_list "$PWD/backup/partition_list.xml" r all reset

# 2. 确认真实活动槽位
python3 -c "d=open('backup/misc','rb').read(); print(d[2048:2052])"   # b'_a' 或 b'_b'

# 3. 用本机 dump 关闭 AVB
./scripts/make-noavb-trustos.sh a backup ./spd_dump_macos_arm64
./spd_dump_macos_arm64 --wait 300 --kick --verbose 1 \
  w_force trustos_a tos-noavb-a.img reset

# 4. 往【活动槽】刷 Magisk init_boot
./spd_dump_macos_arm64 --wait 300 --kick --verbose 1 \
  w_force init_boot_a magisk_community.img reset

# 5. 修 magisk 路径，否则 su 永远被拒
python3 scripts/fix-init-boot.py magisk_community.img init_boot_fixed.img
# 同样方式刷入 init_boot_fixed.img，然后补全 Magisk 环境（SKILL.md 第 5 关）

# 6. 装高级后台
adb install -r UFI-TOOLS.apk

# 7. 可选：OpenWrt 虚拟机（需要 /dev/kvm、/dev/net/tun 和 root）
./scripts/deploy-openwrt.sh --guest-ip 192.168.0.254 --disk 1G
```

第 3、4 步需要设备进入 BootROM。**先**启动 `spd_dump` 命令，**再**通过设备
自己的 Web API 触发软重启：`zte-login.py <host> <password> --reboot`。
直接拔插线通常会直接启动进 Android，窗口一闪就没了。

各道验证闸门见 `SKILL.md`。四条都要过；最容易被忽略的是 `/cache/magisk.log`
里有没有出现 `Running post-fs-data.d scripts` —— 这一行决定了模块和开机脚本是不是
真的能跑。

## 救砖

只要 BROM 还在，一切都不是终局。

```bash
./spd_dump_macos_arm64 --wait 300 --kick --verbose 1 \
  w_force init_boot_a backup/init_boot_a \
  w_force trustos_a  backup/trustos_a \
  w_force misc       backup/misc reset
```

**回滚 `misc` 不是可选项。** 如果 bootloader 正在试启动另一个槽、重试计数已经
归零，只修 `init_boot` 依然会循环重启。这个坑我们踩过好几轮。

## 风险

这动的是启动链上的分区，而这台设备往往是你唯一的上行网络。会失去保修，刷写
途中的异常状态可能让它暂时开不了机。备份不是走形式 —— 它就是恢复路径。
本项目在实测中靠它恢复了七次以上。

仓库不重新分发任何固件、Magisk 或 UFI-TOOLS 二进制。只有脚本、实测结论，和
一个预编译的 `spd_dump`。

## 致谢

站在这些项目肩上：
[TomKing062/spreadtrum_flash](https://github.com/TomKing062/spreadtrum_flash)
（`spd_dump`）、[kanoqwq/UFI-TOOLS](https://github.com/kanoqwq/UFI-TOOLS)、
[topjohnwu/Magisk](https://github.com/topjohnwu/Magisk)，以及
[againrivers/zte-f50pro-b28-root](https://github.com/againrivers/zte-f50pro-b28-root)
—— 它的 B28 笔记是这件事的起点，上面的更正就是我们的机器与它分歧的地方。

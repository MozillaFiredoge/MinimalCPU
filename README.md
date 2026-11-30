# MinimalCPU

一个用于研究 RISC-V 微架构的可综合 SystemVerilog 工程。自研核在 Verilator 中执行 RV32IMA，支持 M/S/U 特权态和无缓存的 Sv32 页表遍历。仓库包含可在两种总线延迟下复现的分页负载，以及逐笔可查的物理页表流量。Linux shell 的启动基线运行在 QEMU 上。

## 启动

下面两条 PowerShell 命令分别运行完整验收和交互式 Linux。

```powershell
wsl -d Ubuntu-24.04 --cd /mnt/d/Projects/MinimalCPU --exec make check
wsl -d Ubuntu-24.04 --cd /mnt/d/Projects/MinimalCPU --exec make qemu
```

在 Linux 项目根目录中可直接运行以下命令。

| 命令 | 结果 |
| --- | --- |
| `make qemu` | 打开 BusyBox 交互串口。依次按 Ctrl+A、X 退出 QEMU。 |
| `make qemu-smoke` | 冷启动，等待 shell，执行客户机命令并核对 `GUEST_OK riscv32 sv32`。串口记录在 `build/qemu-serial.log`。 |
| `make rtl-smoke` | 汇编裸机程序，在零等待和三拍等待下运行同一镜像，比对串口、提交轨迹和访存计数。报告在 `build/rv32_core/smoke/`。 |
| `make stage2` | 在 Verilator 上运行 ISA、特权态、中断、分页、缺页重试和两个局部性负载。可分别执行 `isa-test`、`priv-test`、`sv32-test`。 |
| `make mmu-baseline` | 重跑两个无缓存负载，逐笔核对物理地址，生成 `build/rv32_core/stage2/uncached-baseline.json`。 |
| `make stage2-reference` | 让 QEMU 和 RTL 运行六个相同的参考镜像，逐个核对串口 `PASS`。参考版的特权态与分页用例跳过特定于本平台的物理地址洞及未对齐访问策略。 |
| `make rtl-run WAIT=4` | 以指定总线等待周期运行，生成 `build/rv32_core/stats.json` 和 `retire.csv`。 |
| `make check` | 执行 QEMU Linux 启动、原有冒烟测试、流量计数和阶段二全部 RTL 与 QEMU 对照回归。用 `make lint` 静态检查 RTL。 |
| `make synth` | 用 Yosys 映射通用四输入 LUT，生成 `build/rv32_core/synth/area.json`。 |

研究新负载时，`make rtl-run IMAGE=program.bin MAX_CYCLES=1000000` 可以加载链接到 `0x80000000` 的裸机平坦二进制。`make qemu LINUX_IMAGES=/path/to/images` 可以直接使用自己的 `fw_dynamic.bin`、`Image` 和 `rootfs.gz`，这个入口以只读方式使用指定目录。

Ubuntu 24.04 的运行依赖如下。可选的 `synth` 目标还需要 `yosys curl unzip`，在 Linux x86-64 上自动获取并校验 sv2v 0.0.13。其他架构可用 `SV2V=/path/to/sv2v` 指定已安装的前端。

```sh
sudo apt install build-essential python3 verilator qemu-system-misc binutils-riscv64-unknown-elf
```

QEMU 首次运行会下载约 11 MiB 的固定版本归档。脚本核对归档和三个镜像各自的 SHA-256，之后可以离线启动。镜像来自 Beresheet v0.1.0，包含 OpenSBI 1.9、Linux 6.9.0 和 BusyBox initramfs。QEMU 使用 `virt` 自己的设备树、单核和 128 MiB RAM，由上游 `/init` 启动串口 shell。内核和根文件系统可按同一版本的 Buildroot 配置重新构建。[镜像发布](https://github.com/VladislavPerepelichnyi/Beresheet_core/releases/tag/v0.1.0) · [上游软件配置](https://github.com/VladislavPerepelichnyi/Beresheet_core/tree/v0.1.0/firmware/linux)

## RTL 与观测接口

`rtl/rv32_core.sv` 管理多周期顺序执行和精确提交。译码、整数执行、迭代乘除法、特权态和页表遍历位于独立的 RTL 模块。

| 功能 | 当前实现与验证 |
| --- | --- |
| RV32IM | 自然对齐的字节、半字和字访存。乘除法使用 32 步迭代数据通路。96 对操作数覆盖全部 8 条 M 指令，包括除零、有符号溢出和混合符号高半乘积。 |
| RV32A | LR.W、SC.W 和 9 种 AMO.W。保留集是一个物理字，AMO 的读和写在单核独占端口上连续完成。回归覆盖 `aq/rl`、保留失效、虚拟别名和读写权限。 |
| 特权态 | 实现 CSR 读写、M/S 异常委托、直接与向量入口、MRET/SRET、WFI、中断屏蔽及 cycle/time/instret。测试实际触发 M 与 S 的软件、定时器、外部中断，检查处理程序收到的原因、返回 PC 和状态位。 |
| Sv32 | 32 位虚地址、34 位物理地址，支持 4 KiB 页与 4 MiB 大页、U/R/W/X 权限、SUM/MXR/MPRV 和硬件 A/D 写回。ASIDLEN 为 0。每次翻译都重新读取页表，SFENCE.VMA 执行时先前的遍历已完成。该配置使用单 hart、单内存主设备，PMP 表项数为 0。 |

**物理访存。** 端口支持一笔在途事务，34 位地址按 4 字节对齐。请求端在等待期间保持有效请求稳定。上升沿 `bus_valid && bus_ready` 完成一次传输。`bus_wstrb` 的四位对应小端字节通道，全零表示读。128 MiB RAM 从 `0x80000000` 开始。UART 发送寄存器位于 `0x10000000`，发送就绪中断接 PLIC 源 10。仿真平台实现该源的 M/S 两个上下文，以及 CLINT 的 MSIP、mtime 和 mtimecmp。每个模拟周期推进一个计时器 tick。向 `0x00100000` 写入 `0x5555` 结束成功测试。

**流量计数。** `rtl/cpu_types.sv` 定义总线请求的来源。`sim/traffic.hpp` 在宿主机用 64 位计数器记录已完成的物理事务，包括收到错误响应的事务。等待拍只增加 `cycles`。数据类包含 MMIO，页表项 A/D 位的写回属于页表写。

| 来源 | JSON 字段 |
| --- | --- |
| 取指 | `fetch` |
| 数据 | `data_reads`、`data_writes` |
| 页表 | `ptw_reads`、`ptw_writes` |

`rtl/rv32_sv32.sv` 通过同一端口以 `PAGE_TABLE` 发出根页表读、下级页表读和 A/D 写回。客户软件显式建表和修复页表的存储计为数据写。页表所在物理地址返回总线错误时，核按原取指、读或写访问报告 access fault，并将原虚地址存入 xTVAL。

**架构提交与陷入。** 在上升沿 `retire_valid` 时采样按程序顺序提交的指令。`retire.csv` 含提交序号、PC、指令、下一 PC、写回寄存器及结果、条件分支及其实际方向、已提交存储的对齐虚地址、字节掩码与有效数据。同步异常交给客户机处理，该次执行不提交。阶段二各用例的 `wait0/`、`wait3/` 目录同时保存 `uart.log`、`stats.json`、`retire.csv`、`bus.csv` 和 `traps.csv`。物理总线记录中的 kind 取值 0、1、2 分别表示取指、数据、页表。陷入记录含 cycle、epc、cause、tval 和目标特权态。单独使用仿真器时可用 `--bus-trace FILE`、`--traps FILE`，以及在首个同步异常处停止的 `--stop-on-trap`。

## 无缓存 Sv32 基线

`sw/sv32_bench.S` 生成两个镜像。两个循环都在 S 态执行 16 次数据加载。代码使用 4 MiB 可执行页，数据使用 4 KiB 页，页表预置 A/D 位。M 态负责建表和串口验收，因而整个镜像的物理页表流量恰好等于 S 态测量区间的流量。周期和提交数包含启动与验收。

| 负载 | 取指引起的 PTE 读 | 数据根 PTE 读 | 数据叶 PTE 读 | 总页表读 / 写 | 整机周期，等待 0 / 3 拍 |
| --- | ---: | ---: | ---: | ---: | ---: |
| `seq16` 顺序读 16 个不同页 | 129 | 16 | 16 | 161 / 0 | 933 / 2667 |
| `alt2` 在两页间交替读 16 次 | 129 | 16 | 16 | 161 / 0 | 933 / 2667 |

每轮循环取 8 条指令，加上离开 S 态的 ECALL，一共 129 次取指翻译。每次数据加载各读一个根项和一个叶项。回归按 ELF 符号和页序列检查物理总线上的根项地址、叶项地址及目标数据地址。基线 JSON 同时保存每份镜像的 SHA-256，便于核对后续实验的输入。两份镜像都提交 354 条指令，完成 355 次物理取指、22 次数据读和 40 次数据写。含页表在内共有 578 笔传输，每笔等待三拍恰好多出 1734 个周期。

另有两个覆盖权限与写回的负载。`sw/sv32.S` 实测 46 次页表读、4 次页表写，覆盖根页表切换、两种页尺寸、非法 PTE 和物理错误。`sw/page_retry.S` 实测 122 次页表读、4 次写，依次让 U 态存储、加载和取指陷入 S 态。处理程序修改 PTE、执行 SFENCE.VMA，再由 SRET 重试原 PC。回归核对三条指令各提交一次，以及用户存储在修复后只写一次 RAM。

## 接入后续微架构

- **分支预测。** 先用提交轨迹中的 `pc,insn,branch,taken,next_pc` 回放预测策略。接入推测取指后，总线上的错误路径取指也应计入 `fetch`。预测失败的周期损失用运行该策略的 RTL 实测。
- **乱序执行。** 新核可以复用译码和执行模块，复用相同的仿真平台，也可以独立实现核内逻辑。用 `CORE_TOP` 和 `CORE_RTL` 指定新顶层和文件列表。符合当前总线与提交端口契约的核可直接运行 `rtl-smoke`。两颗核执行同一确定性程序时，可逐行比较各自的 `retire.csv`。未来多提交宽度的实现可在仿真适配层按程序顺序展开每拍的提交记录。
- **16 字节翻译缓存。** 以 `rv32_sv32` 为替换边界，让新策略运行相同的 `seq16.bin` 和 `alt2.bin`。固定等待拍数，比对无缓存版本的提交轨迹、页表物理读写及总周期。128 位预算涵盖跨访问保留的内容、标签、权限、有效位和替换状态。权限、A/D、根切换与缺页重试可继续使用上述功能负载检查。用独立的 `BUILD` 目录保存每种配置的仿真与综合结果。

Yosys 0.33 对当前核执行 `synth -flatten -lut 4`，得到 **7166 个通用 LUT4 和 1944 个触发器**，超过 5000 的通用 LUT4 参考线。范围包括核内寄存器堆、架构计数器及观测端口。平台 RAM、UART、CLINT、PLIC 和物理流量计数在 C++ 中。具体 Intel FPGA 的 LE/ALM 占用和时序需按目标器件另测。

## RV32I 冒烟回归

Ubuntu 24.04、Verilator 5.020 和 QEMU 8.2.2 上，Linux shell 返回 `GUEST_OK riscv32 sv32`。裸机程序在 QEMU 和 RTL 上均从串口发送 `PASS`。

| 每笔传输的等待拍数 | 模拟周期 | 提交指令 | 取指 | 数据读 | 数据写 | 页表读 / 写 |
| ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 0 | 119 | 51 | 51 | 9 | 8 | 0 / 0 |
| 3 | 323 | 51 | 51 | 9 | 8 | 0 / 0 |

68 笔物理传输各增加三拍，运行时间恰好多出 204 拍。两次提交轨迹逐条一致。第一阶段 RV32I 核曾用同一流程测得 3502 个 LUT4 和 1060 个触发器。

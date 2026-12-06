# MinimalCPU · RISC-V 微架构实验核

MinimalCPU 是一颗用 SystemVerilog 编写的 RISC-V 顺序核。同一套整数执行、乘除法、原子访存和特权态逻辑可以生成 RV32IMA 或 RV64IMA。RV64 可选择多周期执行或两级流水线。Verilator 仿真会记录每条已提交指令，并在物理总线上分别统计取指、数据和页表访问。

**如果地址翻译缓存只有 16 字节，记住什么最划算？** 默认的 Sv32 遍历器每次都从根页表读起。两种缓存各用 101 位，一种记住 3 个下级页表的位置，另一种记住 2 个完整的地址翻译。用同一份程序运行三种配置，可以在物理总线上逐笔看到它们各自省下了哪些读。

- **自研核在 Verilator 上运行裸机程序。** 已跑通整数乘除、原子指令、M/S/U 特权态和中断。U 态程序缺页时，S 态处理程序可以修复页表并返回原指令继续执行。
- **自研 RV32 核在 Verilator 中启动到 Linux 早期串口。** `make rtl-linux-earlycon` 从复位运行 OpenSBI，进入 S 态 Linux，核对串口版本行及硬件页表读数。QEMU 提供可交互的 BusyBox shell 作软件参照。
- **自研 RV64 核能进入 BusyBox。** OpenSBI 从复位交给 S 态 Linux，内核使用 Sv39 建立地址空间，执行 U 态的 `/bin/sh`。可以在串口运行命令并读取 `/proc`。

## 两级流水线能省多少拍？

运行 `make rv64-pipeline-test` 会用同一份程序对照多周期核和流水线核。三组测量都在 S 态、两项 Sv39 TLB 已命中的窗口中进行，每组从起始标记提交后计到最后一条指令提交。表中每格依次为**多周期 → 两级流水线**。[基准程序](sw/rv64_pipeline_bench.S) · [测量与差分检查](tests/pipeline.py)

| 固定负载 | 提交指令 | 零等待周期 | 三拍等待周期 | 零等待 CPI | 三拍等待 CPI |
| --- | ---: | ---: | ---: | ---: | ---: |
| 连续整数加法，每条使用上一条的结果 | 128 | 256 → 128 | 640 → 512 | 2.00 → 1.00 | 5.00 → 4.00 |
| 条件分支，95 次改变取指方向 | 288 | 576 → 383 | 1440 → 1532 | 2.00 → 1.33 | 5.00 → 5.32 |
| 64 次加载，每次立即使用结果 | 128 | 320 → 192 | 896 → 768 | 2.50 → 1.50 | 7.00 → 6.00 |

流水线按 `PC+4` 取下一条指令，与当前指令的执行重叠。单个物理端口供取指、数据和页表遍历共用，已发起的请求持有端口直到响应。分支窗口的物理取指从 288 次增加到 383 次，恰好多出 95 笔错误路径取指。每笔等三拍时，仅这些额外事务就多等 285 拍，抵消了执行重叠的收益。[取指级](rtl/rv64_fetch_stage.sv) · [端口仲裁与提交](rtl/rv32_core.sv)

前端最多暂存一条指令或取指错误。页尾分支用例在物理总线上观察到了错误路径的无效 PTE 读取和取指错误响应，两者都只在分支真正落入该页时触发异常。用例还核对长乘法与随后取指缺页的先后顺序、加载异常优先级、`FENCE.I` 后的改写指令，以及切换 `satp` 和执行 `SFENCE.VMA` 后的实际代码物理地址。[精确异常与代码重映射](sw/rv64_fetch_redirect.S)

四个 RV64 镜像各跑两种核和两种等待设置，每个镜像的四次运行都核对完整提交序列、异常和物理数据事务。`build/rv64_core/pipeline-tests/comparison.json` 保存镜像及提交轨迹摘要、各窗口的 CPI、物理取指、改向和总线等待拍数。各用例目录保存 `retire.csv`、`bus.csv`、`traps.csv` 与 `timing.csv`。仿真器的 `--timing FILE` 在每次提交时记录累计周期和总线计数，可与提交序号直接对应。单跑旧核基线用 `make rv64-pipeline-baseline`。

## 一个 8 字节取指缓冲能省多少次总线读？

RV64 的物理总线一次返回两条 32 位指令。两级流水线默认关闭取指缓冲，设置顶层参数 `FETCH_BUFFER=1` 会保留最近一次成功取指的整块数据。每次取指仍须通过地址翻译和执行权限检查，之后用物理标签匹配，再用 `PA[2]` 选取指令。64 位数据、31 位标签和 1 位有效位共用 **96 位（12 字节）**，独立于 Sv39 TLB。复位、提交 `FENCE.I`、写 `satp` 或提交 `SFENCE.VMA` 都会清空有效位。平台只允许从 RAM 成功取指。[缓冲与总线仲裁](rtl/rv32_core.sv) · [物理内存模型](sim/platform.hpp)

`make rv64-fetch-buffer-test` 对比同一条两级流水线关闭和开启缓冲的结果。所有数字均来自 Verilator 的物理总线和提交计数。窗口与上一节相同。

| 每笔等待 | 固定窗口 | 物理取指（关 → 开） | 少取指 | 周期（关 → 开） | 少用拍数 |
| ---: | --- | ---: | ---: | ---: | ---: |
| 0 拍 | 连续整数加法 | 128 → 64 | 64 | 128 → 128 | 0 |
| 0 拍 | 条件分支 | 383 → 255 | 128 | 383 → 383 | 0 |
| 0 拍 | 加载后立即使用 | 128 → 64 | 64 | 192 → 192 | 0 |
| 3 拍 | 连续整数加法 | 128 → 64 | 64 | 512 → 320 | 192 |
| 3 拍 | 条件分支 | 383 → 254 | 129 | 1532 → 1145 | 387 |
| 3 拍 | 加载后立即使用 | 128 → 64 | 64 | 768 → 576 | 192 |

零等待时，命中和总线立即返回都在当拍交付指令。三拍等待时，每少一笔物理取指，这三组负载都省三拍。分支窗口按最后一条分支**提交**截止。零等待时对其后继指令的一笔取指已在当拍完成，三拍等待时这笔传输在窗口结束后完成，所以开启缓冲的两个窗口分别计到 255 和 254 次。两者都提交相同的 288 条指令，均有 95 次改向。[窗口与差分检查](tests/pipeline.py)

五份镜像分别在多周期核、原流水线、带缓冲流水线上运行，两种等待设置共 30 次。每个镜像均核对完整提交轨迹，以及每次陷入的 EPC、原因、TVAL 和目标特权态。物理数据事务逐笔比较地址、读写字节掩码、数据、原子标志和错误响应。定向程序让 `FENCE.I` 与已改写的指令共享一个块，也让 `satp` 和 `SFENCE.VMA` 的后继指令留在原物理块，检查提交后是否重新取指。另一个跳转通过尚未缓存翻译的虚地址别名命中同一物理块，仍须走页表并写回 A 位。随后从 S 态降到 U 态，尝试执行缓冲中的指令会得到精确的取指缺页。逐笔 CSV 和汇总 `comparison.json` 位于 `build/rv64_core/fetch-buffer-tests/`。[定向程序](sw/rv64_fetch_buffer.S)

## 在 RV64 核上运行 Linux

在 Linux 或 WSL 的 Ubuntu 中，先安装工具并构建一次镜像。脚本校验四份上游源码，生成 OpenSBI 1.6、Linux 6.9 和静态链接的 BusyBox 1.36.1。三者使用整数 LP64 ABI，可以在同一个没有浮点和压缩指令扩展的 hart 上运行。[镜像构建](tools/build_rv64_linux.sh) · [内核配置](sw/linux/rv64_kernel.config)

```sh
sudo apt install build-essential python3 verilator qemu-system-misc device-tree-compiler \
    gcc-riscv64-unknown-elf binutils-riscv64-unknown-elf clang lld llvm flex bison \
    bc libelf-dev libssl-dev rsync curl xz-utils bzip2
make rv64-linux-images
make rv64-qemu-smoke
make rv64-linux-smoke
make rv64-linux
```

`rv64-qemu-smoke` 和 `rv64-linux-smoke` 使用同一份固件、内核和 initramfs。探针等到串口出现 shell 提示符，执行 `uname -m` 并读取 `/proc/cpuinfo` 的 MMU 类型，预期得到 `GUEST_OK riscv64 sv39`。RTL 的串口记录和总线计数在 `build/rv64_core/linux-shell/`。最后一条命令打开自研核的交互式串口，按 Ctrl+C 结束。单独核对第一条内核版本行可运行 `make rv64-linux-earlycon`。

若使用版本化的 LLVM 工具，可设 `LLVM_BINDIR=/usr/lib/llvm-20/bin`。WSL 下可设 `RV64_WORKDIR=/var/tmp/minimalcpu-rv64` 复用 Linux 文件系统中的编译目录。构建结果位于 `build/linux64/`，后续启动可以离线进行。

在零等待、两项 TLB 的一次实测中，多周期核从复位到首条 Linux 版本行用了 12,454,324 个周期，物理页表读 197 次。从复位到 shell 返回探针结果共 84,588,725 个周期，提交 34,589,660 条指令，物理页表读 1,342,158 次、写 5 次。shell 数据包含等待主机经串口送入命令的时间，会随输入时刻略有变化。

运行以下两条命令，可以在两种等待设置下分别从复位启动原流水线和带缓冲流水线，直到 BusyBox 返回 `GUEST_OK riscv64 sv39`。

```sh
make rv64-pipeline-linux-smoke rv64-fetch-buffer-linux-smoke
make rv64-pipeline-linux-smoke rv64-fetch-buffer-linux-smoke WAIT=3
```

| 每笔等待 | 取指缓冲 | 到 shell 探针的周期 | 物理取指 | 提交指令 |
| ---: | --- | ---: | ---: | ---: |
| 0 拍 | 关 | 50,211,192 | 35,718,521 | 32,762,000 |
| 0 拍 | 开 | 50,211,192 | 19,166,919 | 32,762,000 |
| 3 拍 | 关 | 271,420,434 | 49,254,227 | 44,954,195 |
| 3 拍 | 开 | 174,890,273 | 23,125,041 | 39,367,264 |

零等待的这对样本少取指 16,551,602 次，到 shell 的周期相同。三拍等待的样本提前 96,530,161 拍返回探针。定时器中断和主机送入串口命令的时刻会影响实际执行路径，表中也列出了各自的提交指令数。日志和 `stats.json` 位于 `build/rv64_core/{pipeline,fetch-buffer}/` 下的 `linux-shell/` 或 `linux-shell-wait3/`。交互式串口使用 `make rv64-pipeline-linux` 或 `make rv64-fetch-buffer-linux`。

### Sv39 裸机对照

`make rv64-test` 用 QEMU 和自研核验证 64 位运算、字宽指令、原子访存、M/S 软件中断和 U 态陷入。Sv39 遍历器支持 4 KiB、2 MiB、1 GiB 映射，读写 64 位 PTE，以 34 位物理地址寻址。两项全相联 TLB 用 117 位，包括每项的 27 位虚页号、22 位物理页号、6 位标志、2 位页级别、1 位有效位，以及两项共享的 1 位 LRU。[RV64 指令与特权态测试](sw/rv64_isa.S) · [Sv39 遍历器](rtl/rv64_sv39.sv)

| 同一份 Sv39 测试程序 | 物理页表读 | A/D 写回 | 零等待周期 | 三拍等待周期 |
| --- | ---: | ---: | ---: | ---: |
| 无缓存 | 32 | 2 | 777 | 2037 |
| 两项 TLB | 23 | 2 | 768 | 2001 |

四次执行均提交 347 条指令。测试逐条比较提交、异常以及取指和数据事务，覆盖切换根页表、`SFENCE.VMA` 后重映射、非规范地址与大页对齐。超出 34 位物理总线的访问由 RTL 的板级测试单独核对。[轨迹校验](tests/rv64.py)

## 跑一次 MMU 实验

在 Ubuntu 24.04 或 WSL 的 Ubuntu 终端里，进入仓库根目录，安装依赖并运行对照实验。

```sh
sudo apt install build-essential python3 verilator binutils-riscv64-unknown-elf
make mmu-compare
```

已在 WSL 装好依赖时，也可以从仓库目录的 PowerShell 直接运行同一个实验。

```powershell
wsl -d Ubuntu-24.04 --exec make mmu-compare
```

该命令构建三个 Verilator 模型，在零等待和每笔总线传输等待三拍两种条件下运行七份镜像。`seq16` 和 `alt2` 应显示 `PTW reads 161 -> 146 -> 33`，`same1` 应显示 `161 -> 146 -> 3`。计数、镜像和提交轨迹的 SHA-256 保存在 `build/rv32_core/mmu-compare/comparison.json`。同目录下的 `uncached/`、`root3/`、`tlb2/` 保存原始轨迹。单独复现最初的两个无缓存基准用 `make mmu-baseline`。

## 同样加载 16 次，为什么有时只查 3 次页表？

三个程序执行同一个循环，只改变数据页的访问顺序。表中数值依次为**无缓存 → 3 项根缓存 → 2 项统一 TLB**。每个镜像的六次运行均提交相同的 354 条指令，页表写均为零。周期从 M 态建表计到测试输出完成。

| 数据页访问顺序 | 物理页表读 | 零等待周期 | 三拍等待周期 |
| --- | ---: | ---: | ---: |
| `seq16` · 顺序读 16 个页 | 161 → 146 → 33 | 933 → 918 → 805 | 2667 → 2607 → 2155 |
| `alt2` · 交替读 2 个页 | 161 → 146 → 33 | 933 → 918 → 805 | 2667 → 2607 → 2155 |
| `same1` · 重复读 1 个页 | 161 → 146 → 3 | 933 → 918 → 775 | 2667 → 2607 → 2035 |

**无缓存的 161 次读由 129 + 16 + 16 组成。** 循环和退出 S 态的 `ecall` 共取指 129 次，都映射在同一个 4 MiB 大页上，每次读一个根层叶项。16 次数据加载访问 4 KiB 页，每次各读一个根项和一个叶项。三个基准都预先设置了访问位和脏位（A/D）。

**根缓存省下 15 次数据根项读取。** 16 次加载共用一个下级页表，第一次加载就记住了它的位置。此后总线上只出现数据叶项读，取指仍需读取大页根项，合计 129 + 1 + 16 = 146 次。

**统一 TLB 让取指只查一次页表。** 取指和数据共用两个表项。循环反复取指，代码大页持续命中。`alt2` 的两个数据页争用剩余一项，每次切页都要读根项和叶项，所以它和 `seq16` 同为 1 + 16 × 2 = 33 次。`same1` 的代码页和数据页则可以同时驻留，只需最初的 1 + 2 = 3 次。[基准程序](sw/sv32_bench.S) · [逐笔计数校验](tests/stage2.py)

## 两种缓存怎样花这 101 位？

| 顶层参数 `MMU_POLICY` | 跨翻译保留的状态 | 替换 |
| --- | --- | --- |
| 0 · 无缓存（默认） | 0 位 | — |
| 1 · 根缓存 | 3 ×（10 位 VPN[1] + 22 位下级页表物理页号 + 1 位有效）+ 2 位 = 101 位 | FIFO |
| 2 · 统一 TLB | 2 ×（20 位虚页号 + 22 位物理页号 + 6 位 D/A/U/X/W/R + 1 位页大小 + 1 位有效）+ 1 位 = 101 位 | 全相联，LRU |

TLB 命中时按本次访问的特权态、SUM、MXR 和取指／读／写类型重新检查权限。向已访问的干净页首次成功写入时，遍历器重新找到该页表项，写回 D 位并原位刷新 TLB。失败的 SC 保留干净页的 D 位。旧工程仍可用 `ROOT_CACHE=1` 选择根缓存。[两项 TLB](rtl/rv32_tlb.sv) · [Sv32 遍历器](rtl/rv32_sv32.sv)

当前 ASID 宽度为 0。复位、提交对 `satp` 的写入或提交任意 `SFENCE.VMA` 时，两种缓存都全部失效。回归覆盖切换页表、带虚地址的栅栏、4 KiB 页重映射为 4 MiB 页，并核对新映射的物理地址。频繁切换映射的 `root_cache` 用例中，三项根缓存用了 35 次页表读，两项 TLB 用了 36 次。[失效测试](sw/root_cache.S) · [页大小与权限测试](sw/tlb_pages.S) · [轨迹对照](tests/root_cache.py)

## 从哪里开始改

- **翻译缓存。** 从 Sv32 遍历器入手。16 字节是跨访问保留状态的总预算，缓存内容、标签、权限、有效位和替换信息都占这 128 位。用相同镜像和等待拍数，先核对提交轨迹，再比较页表流量和总周期。[Sv32 遍历器](rtl/rv32_sv32.sv)
- **分支预测。** 两级流水线以顺序取指作为基线。`retire.csv` 记录每条条件分支的 PC、实际方向和下一 PC。可在取指级接入预测策略，通过同一分支窗口测量减少了多少错误路径取指，以及省下多少拍。[取指级](rtl/rv64_fetch_stage.sv) · [轨迹输出](sim/main.cpp)
- **乱序执行（OoO）。** 当前多周期顺序核可作为提交结果的参照。新核可通过 `CORE_TOP` 和 `CORE_RTL` 复用仿真平台，按程序顺序对照寄存器写回和已提交存储。不同配置可用 `BUILD` 指定各自的输出目录。[顺序核](rtl/rv32_core.sv) · [构建入口](Makefile)

## 验证与实现细节

运行 QEMU 或全套回归还需要 RISC-V 系统模拟器，在 Ubuntu 中可用 `sudo apt install qemu-system-misc` 安装。

| 想验证什么 | 在仓库根目录运行 |
| --- | --- |
| 看自研核从串口打印 `PASS` | `make rtl-smoke` |
| 看自研 RV32 核输出第一条 Linux 内核日志 | `make rtl-linux-earlycon`（额外依赖 `device-tree-compiler`） |
| 看 U 态缺页，S 态修复后重试 | `make sv32-test` |
| 比较三种配置的页表流量、失效与架构轨迹 | `make mmu-compare` |
| 启动交互式 Linux | `make qemu`，依次按 Ctrl+A、X 退出 |
| 运行全套回归，包括 QEMU Linux 启动与 RTL 对照 | `make check` |
| 比较两级流水线开关取指缓冲后的三组负载 | `make rv64-fetch-buffer-test` |
| 比较两级流水线开关取指缓冲后的整核面积 | `make synth-rv64-pipeline synth-rv64-fetch-buffer` |
| 比较 RV64 多周期核与流水线整核面积 | `make synth-rv64 synth-rv64-pipeline` |
| 检查 RTL 或比较 RV32 面积 | `make lint` 或 `make synth synth-root-cache synth-tlb` |

Yosys 0.33 将整核映射到通用四输入 LUT。表中两个 RV64 流水线配置从同一版源码综合，只有 `FETCH_BUFFER` 参数不同。

| 配置 | 通用 LUT4 | 触发器 |
| --- | ---: | ---: |
| RV32 无缓存 | 7241 | 1944 |
| RV32 三项根缓存 | 7351 | 2045 |
| RV32 两项统一 TLB | 7417 | 2046 |
| RV64 多周期，两项统一 TLB | 13788 | 3624 |
| RV64 两级流水线，两项统一 TLB | 14295 | 3723 |
| RV64 两级流水线，两项统一 TLB + 8 字节取指缓冲 | 14400 | 3819 |

取指缓冲增加 **105 个 LUT4 和 96 个触发器**。原流水线相对表中的多周期核增加 507 个 LUT4 和 99 个触发器，相对历史版本 `d91f1fc` 的 13,779 个 LUT4 增加了 516 个。各配置均超过项目关注的 5000 LUT4 参考线。平台 RAM、外设和总线流量计数在 C++ 中实现。Intel FPGA 的 LE/ALM 和实际最高频率需按目标器件测量。

<details>
<summary>指令、特权态与缺页测试覆盖了什么？</summary>

- RV32I 支持自然对齐的字节、半字和字访存。RV32M 使用 32 步迭代乘除法，96 对操作数覆盖 8 条指令，包括除零、溢出和混合符号高半乘积。RV32A 包含 LR/SC 和全部 9 种字宽 AMO，回归检查保留失效、虚地址别名和读写权限。[指令测试](sw/isa.S)
- 单 hart 支持 M/S/U、CSR、异常与中断委托、直接与向量入口、MRET/SRET 和 WFI。M 态和 S 态的软件、定时器、外部中断均实际进入处理程序。Sv32 使用 32 位虚地址和 34 位物理地址，支持 SUM、MXR、MPRV 和硬件 A/D 写回。当前 ASID 宽度与 PMP 表项数均为 0。[特权态测试](sw/priv.S) · [分页测试](sw/sv32.S)
- 缺页重试用例让 U 态的存储、加载和取指依次触发缺页。S 态修复映射后，三条指令各提交一次，用户存储只写一次 RAM。无缓存、根缓存、TLB 各产生 122、106、26 次页表读，三者都写回 4 次。[缺页重试程序](sw/page_retry.S)

</details>

<details>
<summary>怎样阅读仿真输出，或运行自己的裸机程序？</summary>

每个阶段二用例的输出在 `build/rv32_core/stage2/<用例>/wait0/` 和 `wait3/`。从 `seq16/wait0/` 开始就能跟随一次无等待的遍历。

| 文件 | 可以看到什么 |
| --- | --- |
| `uart.log`、`stats.json` | 串口输出、周期、提交数和各类物理访存次数 |
| `bus.csv` | 每笔已完成传输的周期、物理地址、数据和错误位。`kind` 为 0、1、2 时分别表示取指、数据、页表。`--bus-trace-full FILE` 还会记录读字节掩码 `read_lanes` 和原子标志 `atomic` |
| `retire.csv` | 按程序顺序提交的 PC、指令、寄存器写回、分支结果和存储的对齐虚地址 |
| `traps.csv` | 异常或中断的周期、EPC、原因、TVAL 和目标特权态 |

总线一次只处理一笔事务，等待时请求保持稳定。RV32 和 RV64 的物理总线地址分别按 4 和 8 字节对齐。`bus_wstrb` 指定小端写入通道，全零表示读，`bus_rstrb` 指定读取通道。上升沿 `bus_valid && bus_ready` 时计数一次，包括带错误响应的传输。软件建表和修复页表项计入 `data_writes`，硬件遍历与 A/D 写回计入 `ptw_reads` 和 `ptw_writes`。[物理总线计数器](sim/traffic.hpp)

三个基准各有 355 次物理取指、22 次数据读、40 次数据写。加上页表读，无缓存共 578 笔传输，根缓存共 563 笔。两项 TLB 在 `seq16`、`alt2` 上共 450 笔，在 `same1` 上共 420 笔。每笔多等三拍，就能从这些总数算出两种等待设置的周期差。

将裸机程序链接到 `0x80000000` 并导出平坦二进制后，可用 `make rtl-run IMAGE=program.bin WAIT=4 MAX_CYCLES=1000000` 运行。平台提供 128 MiB RAM、CLINT、PLIC 和串口。向 `0x10000000` 写字节可发送字符，向 `0x00100000` 写入字值 `0x5555` 结束成功测试。直接调用仿真器时，`--bus-trace FILE` 和 `--traps FILE` 可保存总线与陷入记录，`--stop-on-trap` 可在首个同步异常处停止。[链接脚本](sw/link.ld) · [仿真平台](sim/platform.hpp)

</details>

<details>
<summary>QEMU 镜像、回归与综合环境</summary>

`make qemu-smoke` 自动启动 Linux，并在 shell 执行命令，成功时输出 `GUEST_OK riscv32 sv32`。首次运行约需下载 11 MiB。脚本校验归档及镜像的 SHA-256，之后可离线启动。固定版本为 Beresheet v0.1.0，包含 OpenSBI 1.9、Linux 6.9.0 和 BusyBox initramfs。自备镜像时可用 `make qemu LINUX_IMAGES=/path/to/images`，目录中应有 `fw_dynamic.bin`、`Image` 和 `rootfs.gz`。[镜像发布](https://github.com/VladislavPerepelichnyi/Beresheet_core/releases/tag/v0.1.0) · [上游 Buildroot 配置](https://github.com/VladislavPerepelichnyi/Beresheet_core/tree/v0.1.0/firmware/linux)

`make stage2` 在 Verilator 上运行六个用例，也可用 `make isa-test` 或 `make priv-test` 单独检查指令或特权态。`make stage2-reference` 让 QEMU 和 RTL 运行相同的八份参考固件并核对串口输出。物理地址空洞与未对齐访问策略由本平台的专用用例检查。当前验证环境为 Ubuntu 24.04、Verilator 5.020 和 QEMU 8.2.2。

可选的面积对照需要 `yosys`、`curl` 和 `unzip`。在 x86-64 Linux 上会下载并校验 sv2v 0.0.13，其他环境可用 `SV2V=/path/to/sv2v` 指定已有的前端。三个 RV32 综合目标在 `build/rv32_core/` 下分别生成 `synth/area.json`、`root3/synth/area.json`、`tlb2/synth/area.json`。RV64 报告位于 `build/rv64_core/{tlb2,pipeline,fetch-buffer}/synth/area.json`。

最初的 RV32I 核用相同流程测得 3502 个 LUT4 和 1060 个触发器。原有串口程序仍作为回归用例，在零等待和三拍等待下分别耗时 119、323 个周期，两次都提交 51 条指令。

</details>

# MinimalCPU · RISC-V 微架构实验核

MinimalCPU 是一颗用 SystemVerilog 编写的 32 位 RISC-V 多周期顺序核（RV32IMA）。在 Verilator 里，可以逐条查看已提交的指令，也可以追踪每一笔物理访存。

**如果地址翻译缓存只有 16 字节，哪些查表可以省掉？** 当前核用 Sv32 翻译虚地址时，每次都从根页表查起，直到找到对应的物理页。仓库用两组程序测出无缓存时的查表次数，后续就能用相同的负载比较不同缓存方案。

- **自研核在 Verilator 上运行裸机程序。** 已跑通整数乘除、原子指令、M/S/U 特权态和中断。U 态程序缺页时，S 态处理程序可以修复页表并返回原指令继续执行。
- **Linux 在 QEMU 上启动到 BusyBox shell。** 这条路径用于验证固件、内核和根文件系统，给后续自研核启动 Linux 提供软件参照。

## 跑一次 MMU 实验

在 Ubuntu 24.04 或 WSL 的 Ubuntu 终端里，进入仓库根目录，安装依赖并运行基线。

```sh
sudo apt install build-essential python3 verilator binutils-riscv64-unknown-elf
make mmu-baseline
```

已在 WSL 装好依赖时，也可以从仓库目录的 PowerShell 直接运行同一个实验。

```powershell
wsl -d Ubuntu-24.04 --exec make mmu-baseline
```

看到 `seq16` 和 `alt2` 各打印两行 `PASS` 就跑通了。两行分别对应每笔总线传输等待零拍和三拍。计数和镜像的 SHA-256 保存在 `build/rv32_core/stage2/uncached-baseline.json`。

## 16 次加载为什么会读 161 次页表？

两组程序执行相同的循环，只改数据页的访问顺序。`seq16` 把 16 个页各读一次，`alt2` 交替读取同一对页，各读 8 次。后者反复用到同一对映射，适合观察缓存能否利用这种重复。

| 数据页访问顺序 | 页表读 / 写 | 总周期（零等待） | 总周期（每笔等三拍） |
| --- | ---: | ---: | ---: |
| `seq16` · 0, 1, 2, …, 15 | 161 / 0 | 933 | 2667 |
| `alt2` · 0, 1, 0, 1, … | 161 / 0 | 933 | 2667 |

**129 次读来自取指。** 循环代码映射在一个 4 MiB 大页上，每次取指都读同一个根页表项。16 轮各取 8 条指令，加上退出 S 态的那条 `ecall`，正好是 129 次。

**32 次读来自数据加载。** 数据映射在 4 KiB 页上，每次加载要读一个根项和一个叶项。实验预先设置了访问位和脏位（A/D），因此两组都没有硬件页表写回。周期覆盖整个程序，包括 M 态建表和串口输出。每一笔查表的物理地址都由回归脚本核对。[基准程序](sw/sv32_bench.S) · [计数校验](tests/stage2.py)

## 从哪里开始改

- **翻译缓存。** 从 Sv32 遍历器入手。16 字节是跨访问保留状态的总预算，缓存内容、标签、权限、有效位和替换信息都占这 128 位。用相同镜像和等待拍数，先核对提交轨迹，再比较页表流量和总周期。[Sv32 遍历器](rtl/rv32_sv32.sv)
- **分支预测。** `retire.csv` 已记录每条条件分支的 PC、实际方向和下一 PC，可以先回放轨迹验证预测策略。加入推测取指后，再用 RTL 测误预测的周期代价和错误路径的取指次数。[整数执行](rtl/rv32_execute.sv) · [轨迹输出](sim/main.cpp)
- **乱序执行（OoO）。** 当前多周期顺序核可作为提交结果的参照。新核可通过 `CORE_TOP` 和 `CORE_RTL` 复用仿真平台，按程序顺序对照寄存器写回和已提交存储。不同配置可用 `BUILD` 指定各自的输出目录。[顺序核](rtl/rv32_core.sv) · [构建入口](Makefile)

## 验证与实现细节

运行 QEMU 或全套回归还需要 RISC-V 系统模拟器，在 Ubuntu 中可用 `sudo apt install qemu-system-misc` 安装。

| 想验证什么 | 在仓库根目录运行 |
| --- | --- |
| 看自研核从串口打印 `PASS` | `make rtl-smoke` |
| 看 U 态缺页，S 态修复后重试 | `make sv32-test` |
| 启动交互式 Linux | `make qemu`，依次按 Ctrl+A、X 退出 |
| 运行全套回归，包括 QEMU Linux 启动与 RTL 对照 | `make check` |
| 静态检查或测量通用 LUT4 面积 | `make lint` 或 `make synth` |

当前核经 Yosys 0.33 映射为 **7166 个通用 LUT4、1944 个触发器**，高于项目关注的 5000 LUT4 参考线。统计包含核内寄存器堆和观测端口。平台 RAM、外设和总线流量计数在 C++ 中实现。具体 Intel FPGA 的 LE/ALM 用量需按目标器件另测。

<details>
<summary>指令、特权态与缺页测试覆盖了什么？</summary>

- RV32I 支持自然对齐的字节、半字和字访存。RV32M 使用 32 步迭代乘除法，96 对操作数覆盖 8 条指令，包括除零、溢出和混合符号高半乘积。RV32A 包含 LR/SC 和全部 9 种字宽 AMO，回归检查保留失效、虚地址别名和读写权限。[指令测试](sw/isa.S)
- 单 hart 支持 M/S/U、CSR、异常与中断委托、直接与向量入口、MRET/SRET 和 WFI。M 态和 S 态的软件、定时器、外部中断均实际进入处理程序。Sv32 使用 32 位虚地址和 34 位物理地址，支持 SUM、MXR、MPRV 和硬件 A/D 写回。当前 ASID 宽度与 PMP 表项数均为 0。[特权态测试](sw/priv.S) · [分页测试](sw/sv32.S)
- 分页权限用例实测 46 次页表读、4 次页表写。缺页重试用例实测 122 次读、4 次写。后者让 U 态的存储、加载和取指依次触发缺页。S 态修复映射后，三条指令各提交一次，用户存储只写一次 RAM。[缺页重试程序](sw/page_retry.S)

</details>

<details>
<summary>怎样阅读仿真输出，或运行自己的裸机程序？</summary>

每个阶段二用例的输出在 `build/rv32_core/stage2/<用例>/wait0/` 和 `wait3/`。从 `seq16/wait0/` 开始就能跟随一次无等待的遍历。

| 文件 | 可以看到什么 |
| --- | --- |
| `uart.log`、`stats.json` | 串口输出、周期、提交数和各类物理访存次数 |
| `bus.csv` | 每笔已完成传输的周期、物理地址、数据和错误位。`kind` 为 0、1、2 时分别表示取指、数据、页表 |
| `retire.csv` | 按程序顺序提交的 PC、指令、寄存器写回、分支结果和存储的对齐虚地址 |
| `traps.csv` | 异常或中断的周期、EPC、原因、TVAL 和目标特权态 |

总线一次只处理一笔事务，等待时请求保持稳定。物理地址按 4 字节对齐，`bus_wstrb` 指定小端字节通道，全零表示读。上升沿 `bus_valid && bus_ready` 时计数一次，包括带错误响应的传输。软件建表和修复页表项计入 `data_writes`，硬件遍历与 A/D 写回计入 `ptw_reads` 和 `ptw_writes`。[物理总线计数器](sim/traffic.hpp)

两个基准镜像各提交 354 条指令。355 次物理取指、22 次数据读、40 次数据写和 161 次页表读合计 578 笔传输。每笔增加三拍等待，整机恰好多运行 1734 拍。

将裸机程序链接到 `0x80000000` 并导出平坦二进制后，可用 `make rtl-run IMAGE=program.bin WAIT=4 MAX_CYCLES=1000000` 运行。平台提供 128 MiB RAM、CLINT、PLIC 和串口。向 `0x10000000` 写字节可发送字符，向 `0x00100000` 写入字值 `0x5555` 结束成功测试。直接调用仿真器时，`--bus-trace FILE` 和 `--traps FILE` 可保存总线与陷入记录，`--stop-on-trap` 可在首个同步异常处停止。[链接脚本](sw/link.ld) · [仿真平台](sim/platform.hpp)

</details>

<details>
<summary>QEMU 镜像、回归与综合环境</summary>

`make qemu-smoke` 自动启动 Linux，并在 shell 执行命令，成功时输出 `GUEST_OK riscv32 sv32`。首次运行约需下载 11 MiB。脚本校验归档及镜像的 SHA-256，之后可离线启动。固定版本为 Beresheet v0.1.0，包含 OpenSBI 1.9、Linux 6.9.0 和 BusyBox initramfs。自备镜像时可用 `make qemu LINUX_IMAGES=/path/to/images`，目录中应有 `fw_dynamic.bin`、`Image` 和 `rootfs.gz`。[镜像发布](https://github.com/VladislavPerepelichnyi/Beresheet_core/releases/tag/v0.1.0) · [上游 Buildroot 配置](https://github.com/VladislavPerepelichnyi/Beresheet_core/tree/v0.1.0/firmware/linux)

`make stage2` 在 Verilator 上运行六个用例，也可用 `make isa-test` 或 `make priv-test` 单独检查指令或特权态。`make stage2-reference` 让 QEMU 和 RTL 运行相同的六份参考固件并核对串口输出。物理地址空洞与未对齐访问策略由本平台的专用用例检查。当前验证环境为 Ubuntu 24.04、Verilator 5.020 和 QEMU 8.2.2。

可选的 `make synth` 需要 `yosys`、`curl` 和 `unzip`。在 x86-64 Linux 上会下载并校验 sv2v 0.0.13，其他环境可用 `SV2V=/path/to/sv2v` 指定已有的前端。结果在 `build/rv32_core/synth/area.json`。

最初的 RV32I 核用相同流程测得 3502 个 LUT4 和 1060 个触发器。原有串口程序仍作为回归用例，在零等待和三拍等待下分别耗时 119、323 个周期，两次都提交 51 条指令。

</details>

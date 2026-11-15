# TinyGPU: a small four-lane processor for vector math

![tests](https://github.com/rewap23/tinygpu/actions/workflows/tests.yml/badge.svg)
 
A small GPU-style core written from scratch in Verilog. One instruction is broadcast to four lanes, and each lane runs it on its own data. The central idea: **one instruction is sent to four lanes, and each lane applies it to its own data.** That is called SIMD/SIMT-style execution. This project is small enough to simulate on a laptop, however, it is not a complete or commercially realistic GPU.

This project is a model of a tiny GPU-like processor written in Verilog. It runs a small program that can add, subtract, or multiply two arrays:

```text
C[i] = A[i] + B[i]
C[i] = A[i] - B[i]
C[i] = A[i] * B[i]
```

## Architecture

![tinygpu architecture](arch.png)

The box is one lane. the processor has four copies: lane 0, 1, 2, and 3.
Each copy has its own registers, ALU, and mask. The decoder sends the same
instruction to every copy, but each works on different values. They use the
shared data memory to load inputs and store results.

## Execution & Quick Start

```bash
# macOS
brew install icarus-verilog yosys graphviz
 
git clone https://github.com/rewap23/tinygpu && cd tinygpu
make all                         # 5 testbenches + 3 kernels x (8 and 7 threads)
make core KERNEL=vecmul N=7      # one kernel, 7 threads (lane 3 masked in block 1)
make synth                       # number of gate per module
make schematic                   # build/src/alu_2bit.svg (2-bit ALU to keep the picture of ALU gates small)
```
 
Expected output of `make all` (condensed):
 
```text
PASS tb_alu: 262144 vectors
PASS tb_regfile
PASS tb_decoder: 65536 instructions
PASS tb_scheduler
PASS tb_core (N=8)      # x3 kernels
PASS tb_core (N=7)      # x3 kernels
```

## How it works

1. The **host** in this project is the **testbench**. The host/testbench loads the program into instruction memory and input values(the arrays) into data memory, starts the processor.
2. The **scheduler** fetches an instruction and sends it to the **decoder**, which identifies the operation code and register numbers.
3. The **decoder** sends these signals to all **lanes**. Each lane reads its own values from its private memory, or **register file**. 
4. Each lane's **ALU** performs the calculation. Anything that needs to be loaded or stored, the lane will add to the shared data memory.
5. The **writeback** will then choose the result to save. 
6. On the clock edge, active lanes store results in their registers (stores instructions write to memory).
7. The scheduler moves to the next instruction or block, and repeats.
8. When the program finishes, the host reads the results from the data memory.

### What is a lane?

A **lane** is one small worker. There are four lanes in the default core. Each lane has its own:

- **Register file:** small private storage for values the lane is using. ([`src/regfile.v`](src/regfile.v))
- **ALU:** calculator for add, subtract, and multiply (needed for vector math). ([`src/alu.v`](src/alu.v))
- **Write-back logic:** chooses which value to save in a register. ([`src/writeback.v`](src/writeback.v))

The lanes share the instruction stream and data memory. They receive the same operation and register numbers, but their register contents can differ.
That lets them execute the same instruction on different array elements at the same time.

For example, when all lanes run `ADD`, lane 0 adds its two values, lane 1
adds its own two values, and so on. The instruction is shared; the data is per lane. This idea holds when all lanes run `SUB` or `MUL`.

### What happens during one instruction?

The scheduler has three states:

1. **IDLE:** Waits for the host to start the program.
2. **FETCH:** Reads the instruction at the program counter (PC).
3. **EXEC:** Decodes and run that instruction on the lanes.

The processor uses one FETCH cycle and one EXEC cycle per instruction.
During EXEC, the lanes' register or memory writes happen at the rising edge
of the clock. After an ordinary instruction, the scheduler advances the PC.
After `RET`, it either starts the program again for the next group of lanes,
or marks the whole job done.

In Verilog, `assign` and `always @(*)` describe logic that responds to
inputs. `always @(posedge clk)` describes stored state that changes on a
clock edge. A variable declared `reg` is not necessarily a physical
register; the clocked behavior is what makes it storage.

### Watching one instruction on the waveform

![waveform of lane 1](docs/lane1_waveform.png)

As shown in the image above, in GTKWave, the waveform is read left to read (time moves forward) and each row shows a specific signal's value. A rising clock edge is when the registers and memory writes take effect.

| Signal | What it tells us |
|---|---|
| clk | Represents the Clock. In this simulation, it rises every 10 ns. At each rising edge, stored values(PC, state, registers, memory) can update. |
| state | Represents what the scheduler is doing: 00 = IDLE, 01 = FETCH, 10 = EXEC. All instructions go through FETCH and then EXEC. |
| pc | The instruction number in instruction memory. During EXEC, it identifies the instrucion that is running. |
| ir | The instruction that is fetched shown in bits or hex (machine code of instruction at pc) |
| reg_we | Shows register writes. When high during EXEC, lane 1 is writing a value into one of its registers |
| mem_addr | The lane's current memory address input, it is useful for LDR and STR instructions |
| mem_rdata | The value that is read from data memory at mem_addr |
| wd | The value selected to write into lane 1's register when reg_we is high. |

### How four lanes cover many elements

Each lane has a fixed lane number, called `threadIdx` here:

| Lane | `threadIdx` |
|---:|---:|
| 0 | 0 |
| 1 | 1 |
| 2 | 2 |
| 3 | 3 |

The program calculates an element index for each lane:

```text
index = blockIdx * 4 + threadIdx
```

The four lanes in block 0 process elements 0 through 3. If there are more
elements, the scheduler advances `blockIdx` and runs the same program again;
block 1 processes elements 4 through 7, and so on.

If the number of requested elements is not a multiple of four, the last
block has an out-of-range lane. The **thread mask** checks whether that
lane's index is less than the requested thread count. An inactive lane
still receives the instructions, but it cannot write a register or store
to memory.

## Source files and components

| File | What it is | What it does |
|---|---|---|
| [`src/alu.v`](src/alu.v) | Arithmetic Logic Unit | Computes arithmetic results such as addition, subtraction, and multiplication from the two input values. |
| [`src/decoder.v`](src/decoder.v) | Decoder | Splits the 16-bit instruction into its opcode (operation code), register numbers, and immediate value. |
| [`src/regfile.v`](src/regfile.v) | Register File | Stores each lane's general-purpose registers, reads two values at once, and provides the read-only special registers. |
| [`src/core.v`](src/core.v) | Core | Connects the host interface, memories, scheduler, decoder, and lanes to form the GPU. |
| [`src/dmem.v`](src/dmem.v) | Shared Data Memory | Stores array data and results; the host and all lanes can access it. |
| [`src/imem.v`](src/imem.v) | Instruction Memory | Holds the kernel's instructions for the scheduler to fetch. |
| [`src/isa.vh`](src/isa.vh) | Instruction Set | Defines the instruction opcodes and special register numbers used by the hardware. |
| [`src/lane.v`](src/lane.v) | Lane | Executes instructions for one thread using its registers and ALU, and connects to shared data memory. |
| [`src/scheduler.v`](src/scheduler.v) | Scheduler | Controls instruction fetch and execution, advances through thread blocks, and signals when the kernel is done. |
| [`src/thread_mask.v`](src/thread_mask.v) | Thread Mask | Marks lanes active only when their thread index is in range, preventing extra lanes from writing results. |
| [`src/writeback.v`](src/writeback.v) | Write-back Logic | Selects the ALU result, constant, or loaded memory value to write into a lane's register. |

# TinyGPU: a small four-lane processor for vector math

![tests](https://github.com/rewap23/tinygpu/actions/workflows/tests.yml/badge.svg)
 
A small GPU-style core written from scratch in Verilog. One instruction is broadcast to four lanes, and each lane runs it on its own data. The central idea: **one instruction is sent to four lanes, and each lane applies it to its own data.** That is called SIMD/SIMT-style execution. This project is small enough to simulate on a laptop, however, it is not a complete or commercially realistic GPU. It runs a small program that can add, subtract, or multiply two arrays:

```text
C[i] = A[i] + B[i]
C[i] = A[i] - B[i]
C[i] = A[i] * B[i]
```

**[Live visualizer: step through TinyGPU cycle by cycle](https://rewap23.github.io/tinygpu/)**

## Architecture

![tinygpu architecture](arch.png)

## Execution & Quick Start

```bash
# macOS
brew install icarus-verilog yosys graphviz
# Linux or Ubuntu
sudo apt-get update && sudo apt-get install -y iverilog yosys graphviz
 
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

The scheduler uses a FSM (finite state machine). A FSM is a circuit with a limited set of states that keeps track of which step it's on and changes steps based on inputs. The scheduler has three states:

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
register, rather the clocked behavior is what makes it storage.

### Watching one instruction on the waveform

![Waveform of Lane 1 executing LDR r4, r4](docs/lane1_waveform.png)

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

## Instruction set
 
Every instruction is 16 bits:
 
```text
 15    12 11     8 7      4 3      0
+--------+--------+--------+--------+
| opcode |   rd   |   rs   |   rt   |   R-type: ADD SUB MUL LDR STR
+--------+--------+--------+--------+
| opcode |   rd   |      imm8       |   I-type: CONST
+--------+--------+-----------------+
```
 
| Opcode | Instruction | Meaning |
|---:|---|---|
| 0 | `NOP` | do nothing |
| 1 | `ADD rd, rs, rt` | rd = rs + rt |
| 2 | `SUB rd, rs, rt` | rd = rs − rt |
| 3 | `MUL rd, rs, rt` | rd = rs × rt (low 8 bits) |
| 4 | `CONST rd, imm` | rd = imm (0–255) |
| 5 | `LDR rd, rs` | rd = mem[rs] |
| 6 | `STR rs, rt` | mem[rs] = rt |
| 7 | `RET` | this block is finished |
 
Each lane has 16 registers: r0–r12 are general purpose; r13 = `blockIdx`, r14 = `blockDim`,
r15 = `threadIdx` are read-only (like CUDA's built-ins).
 
## Kernels
 
| Kernel | Computes | File |
|---|---|---|
| vecadd | C[i] = A[i] + B[i] | [`sw/vecadd.asm`](sw/vecadd.asm) |
| vecsub | C[i] = A[i] − B[i] | [`sw/vecsub.asm`](sw/vecsub.asm) |
| vecmul | C[i] = A[i] × B[i] (8-bit, wraps) | [`sw/vecmul.asm`](sw/vecmul.asm) |
 
`sw/asm.py` turns a `.asm` file into 16-bit machine words that the testbench loads into instruction memory.
 
The vecadd kernel is equivalent to this CUDA:
 
```cuda
__global__ void vecadd(u8 *A, u8 *B, u8 *C, int n) {
    int i = blockIdx.x * blockDim.x + threadIdx.x;
    if (i < n) C[i] = A[i] + B[i];      // the `if` is thread_mask.v
}
```
 
Trace from `make core` (8 threads, 2 blocks). The four lanes present four different addresses in the same cycle:
 
```text
t=915000  blk=0 pc= 6 LDR rd=r4 rs=r4 | mask=1111 | rs val:   0   1   2   3
t=1175000 blk=1 pc= 6 LDR rd=r4 rs=r4 | mask=1111 | rs val:   4   5   6   7
host: kernel finished in 53 cycles
  C[0] =  11  (A=10, B=1)   ...   C[7] =  88  (A=80, B=8)
```

## Verification
 
| Testbench | What it checks | Cases |
|---|---|---:|
| [`tb_alu`](tb/tb_alu.v) | every op × every `a` × every `b` | 262,144 |
| [`tb_regfile`](tb/tb_regfile.v) | writes appear only after the clock edge; both read ports; r13–r15 are read-only | directed |
| [`tb_decoder`](tb/tb_decoder.v) | every possible 16-bit instruction splits into the right fields | 65,536 |
| [`tb_scheduler`](tb/tb_scheduler.v) | FETCH/EXEC order, next block on `RET`, `done` timing | directed |
| [`tb_core`](tb/tb_core.v) | end to end (wires everything together): load kernel + data -> launch -> check every C[i]; masked lanes must not write | 3 kernels × 2 sizes |
 
`make all` fails if any testbench prints `FAIL`.
 
## Synthesis results
 
`make synth` uses Yosys 0.33. The synthesis output uses generic cells, meaning Yosys translated the Verilog into basic logic gates/pieces (Ex. muxes and flip-flops) and not cells for a specific FPGA or chip. Additionally, this synthesis keeps the hierarchy, meaning the design's boundaries are followed (shows counts for modules separately).

Results of `make synth`:
 
| Module | Copies | Cells each | Notes |
|---|---:|---:|---|
| decoder | 1 | 0 | only wires |
| scheduler | 1 | 177 | 36 flip-flops + next-state logic |
| imem | 1 | 1,089 | 512 flip-flops + one read mux |
| **dmem** | 1 | **6,107** | 512 flip-flops + 5 read ports + 5 write ports |
| alu | 4 | 257 | no flip-flops (purely combinational) |
| regfile | 4 | 487 | 128 flip-flops + 2 read muxes |
| writeback | 4 | 48 | 3:1 mux |
| thread_mask | 4 | ~35 | adder + comparator |
| **Total** | | **10,711** | |

**What this shows:** data memory is 57% of the design, because every lane gets its own read port (a 64:1 mux, 8 bits wide) and write port. Control (scheduler + decoder) is under 2% and is shared by all four lanes, which is the main argument for SIMT. Real GPUs avoid a port per thread with banked shared memory and memory coalescing.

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

## Future additons
- [ ] Utilizing OpenROAD to see physical layout
- [ ] Banked shared memory (Split dmem into 4 banks)
- [ ] Branches + divergence (lanes can take different paths)
- [ ] MAC instruction + matmul kernel
- [ ] Pipelining - overlapping FETCH and EXEC and handling data hazards
- [ ] cocotb + formal verification

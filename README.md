# CC Reactor Controller

A touch-screen controller for a **passively cooled Extreme Reactors 2** reactor, for **CC:Tweaked**.
Made for a **2 wide × 3 tall** (36 × 38 characters) or **2 wide × 4 tall** (36 × 52) advanced monitor at text scale 0.5. On a 2×4 the graphs move onto the main page and the GRAPHS tab goes away.

Inspired by [Kasra-G/ReactorController](https://github.com/Kasra-G/ReactorController).

## Install

On an advanced computer, connected to the reactor's computer port and to the monitor (touching them or through wired modems):

```
wget run https://raw.githubusercontent.com/CaptJacko7890/cc-reactor-controller/main/install.lua
```

It downloads `reactor.lua`, writes `startup.lua` so it runs on boot, and starts it. Run the same command again to update.

## Screens

- **MAIN**: buffer gauge with your min/max lines, big buffer %, a rod indicator, net FE/t and time to full/empty, a 1-minute buffer graph, a picture of the core with each control rod, casing and fuel temperatures, gen/drain, fuel, waste and efficiency.
- **GRAPHS**: buffer %, generation vs drain, and rod level over 1 min, 10 min or 1 hour.
- **SETTINGS**: buffer target, manual rods, safety temperature, waste auto-eject, eject now.
- **ON / OFF / AUTO** buttons on every page.

## How AUTO works

The rods follow where the buffer sits inside your min-max band: at or below MIN the rods are fully out, at or above MAX they are fully in, and in between they are in proportion. The rods move at most 5% per half second, so they don't jump around. With the rods fully in, the reactor burns almost no fuel, so it never needs switching off.

## Safety

- If the casing goes above the set temperature, the rods go fully in until it has cooled by 10%.
- Waste is ejected automatically once it reaches the set amount (needs an access port set to output). Set it to `off` to disable.

## Settings file

`/reactor.cfg` holds every setting. Things only editable there:

- `coreSize`: e.g. `"7x7x9"`; the mod doesn't report the reactor's size, so type it here to show it.
- `monitor` / `reactor`: peripheral names, if you have more than one.
- `textScale`: default 0.5.
- `maxRodStep`: how fast AUTO moves the rods (% per half second).

Press **Q** on the computer to stop the program.

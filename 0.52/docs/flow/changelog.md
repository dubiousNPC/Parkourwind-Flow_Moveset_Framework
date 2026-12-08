v1.3

- no longer needs SharedRay. FLOW reads the ray the game already casts for the crosshair (OpenMW 0.52), and casts its own only when that one can't see (terrain, or a wall further than the crosshair reaches)

- no longer needs AnimRefresh. FLOW keeps its own pose through a first/third person switch, and the pose is back on the very first frame drawn after the switch (with AnimRefresh it blended back in over a few frames)

- move sfx added. multiple variants for vault, mantle, roll, wall jump, ledge hang, letting go, and some nice meaty slaps for stumbles. 
- and a special debug sound for a refused climb from a ledge hang (off by default)

- first person camera tilt for vault and mantle, the vault leaning with its animation (left, straight over, or right). quick dip for landing roll

- a stumble is now a critical failure, rarer with good Luck, likelier with weight carried and much likelier as fatigue runs out (never certain). Optional: Low Stamina Denies Maneuvers (off by default)

- Vault and Mantle need movement

- wall jump: in 3rd person forward into the wall is enough, no need to look up

- ledge hang logic improved, fails less

- SuperSettingsRenderer for sliders

v1.2

- improved 1stP Mantle animations

- back to let go: hold [Back] in a Ledge Hang will release and drop down

- reads for sky in interior check so mournhold counts

- rooms without a sky now get stricter safeties:
 -  every landing spot needs a roof above and a floor below.
 -  a ledge needs room to stand on it.
 -  hands must reach the ledge without passing through anything.
 -  safety check post manuever added

 - controller support improved

- weapon wielding during mauevers logic improvement (thanks foxunder)

- water:
 - climbing out now always climbs onto the edge.
 - a jump tap a stroke too far from the rock was lost. Holding Jump now keeps trying.
 - edge detection improved
 - edges more than about 110 above the water are still out of reach

- reach, climb height bands and the skydive minimum height are exposed in settings menu
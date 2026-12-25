# The HVAC Creator

The HVAC creator builds complete HVAC systems from a single declarative input: a Hash (or JSON
document) describing the systems you want, rather than a sequence of calls that assemble them.

```ruby
OpenstudioStandards::HVAC.apply_hvac(model, spec)
```

The zones must already exist in the model. `apply_hvac` returns a build context exposing what it
created, indexed by name.

The input format is defined by
[`hvac_creator_schema.json`](../lib/openstudio-standards/hvac/hvac_creator_schema.json), a JSON
Schema (draft 2020-12). Working examples live in
[`creator/examples/`](../lib/openstudio-standards/hvac/creator/examples) and are exercised by the
test suite, so they cannot drift from the code.

## Strict builds

```ruby
OpenstudioStandards::HVAC.apply_hvac(model, spec, strict: true)
```

By default a spec builds as far as it can. A key the schema does not declare, or a value that
cannot take effect, is logged as a warning and dropped. A strict build refuses such a spec, so a
spec written by hand either builds exactly what it says or fails naming the part
that would not take effect:

- **Schema check.** The whole spec is validated against the JSON Schema first: undeclared keys
  anywhere, values outside an enum, and wrong types. This needs the `json_schemer` gem. The
  OpenStudio CLI does not ship it, so there the check is skipped with a log message.
- **Warnings raise.** Every creator warning raises instead of being logged, for example:
  - an unrecognized key on a component;
  - a `schedule_name` on equipment with no availability schedule;
  - a night cycle on a plant loop;
  - a condenser loop setpoint that a waterside economizer replaces
    (see [Values that reach the model](#values-that-reach-the-model)).
- **Names that are not applied raise.** A name the model has already, which OpenStudio would
  number, or an EnergyManagementSystem name with spaces in it. See
  [Referring to things by name](#referring-to-things-by-name).
- **Unread keys raise.** A key no builder read has no effect on the model, so the build is
  refused, listing every such key by its spec path. See [Keys no builder read](#keys-no-builder-read).

`apply_hvac` builds non-strict unless it is asked; a spec given to
`create_typical_building_from_model` is built strictly unless it is not
(see [Building a typical model from a spec](#building-a-typical-model-from-a-spec)).

## Checking a spec first

```ruby
check = OpenstudioStandards::HVAC.check_hvac_spec(model, spec)
check[:valid]          # => false
check[:errors]         # => ["plant_loop_info[1].supply_branches[0][0]: OpenStudio rejected -0.8 for ...", ...]
check[:warnings]       # => []
check[:schema_checked] # => false when json_schemer is not installed
```

A build stops at its first error. `check_hvac_spec` builds the spec in a copy of the model, goes on
past each error, and returns them all, each with its spec path; the model itself is not changed.
After an entry fails, its components are built one at a time, so two bad coils in one air system are
two errors. The check is for a strict build unless it is given `strict: false`, when what only a
strict build refuses is listed under `:warnings`.

A malformed spec (an unknown `obj_type`, a missing name, a reference to nothing) is not built, so
its report holds the structural and schema errors only, and correcting those can bring up others.
An entry that uses a system that failed can fail because of it.

## When a build fails

A build that raises removes the objects it had added, so the corrected spec can be applied to the
same model under the same names. It does not undo changes to objects that were there before: a zone
it moved to a new air loop is not put back on the old one, and an air loop an `existing` entry
changed stays changed. A schedule, curve or construction it added that the model now uses is left,
since the object using it would be left without one. Where that matters, check the spec first.

## What fails any build

Whether strict or not, a value or connection OpenStudio refuses raises. Most OpenStudio setters
validate their argument and return false when they refuse it, leaving the field at its default, and
the calls that connect objects (`addToNode`, `addDemandBranchForComponent`) do the same. Only a few
of those refusals are logged. So every setter and connection call in the creator goes through
`CheckedSetters#checked`, which raises naming the object, the call, the value, and the spec key
where the builder gives it. Examples:

- an outdoor-air fraction schedule whose type limits are not fractional;
- an efficiency outside its field's bounds, or a string where the field takes a number;
- a sizing, controller or heat exchanger choice the field does not offer;
- a named pump or fan curve type the creator does not know;
- a chiller or plant heat pump whose `condenser_type` disagrees with its `condenser_loop_name`:
  connecting to a condenser loop is what makes it water cooled.

`test_checked_setters.rb` fails on any creator setter or connection call whose result is dropped.

A key whose value is one of a fixed set of choices is an enum in the schema, so the schema check
catches a mistyped value before the build does. For a key that sets an OpenStudio choice field the
enum is that field's own list of choices (`test_schema_choices.rb` asserts they match). The few
choices a builder interprets itself, such as a packaged terminal unit's `fan_type` and
`heating_type`, are enums too, and the builder refuses a value outside them.

An error raised while building names where in the spec it came from, as the path of the entry or
component being built:

```
plant_loop_info[0].supply_branches[1][0]: OpenStudio rejected -0.8 for BoilerHotWater 'Boiler 2' setNominalThermalEfficiency
```

The error is a `SpecError` (an `ArgumentError`) whose `path` holds that location.

## Keys no builder read

`apply_hvac` records which keys of the spec the builders read, and afterwards lists the keys
nothing read. Such a key has no effect: the schema may declare a key the builders never look at, a
builder may read a key under one option and not another, and of two keys for the same setting only
the first may be consulted.

```ruby
context = OpenstudioStandards::HVAC.apply_hvac(model, spec)
context.unread_keys # => ["air_system_info[0].design_info.some_key"]
```

A strict build raises on them; a normal build logs a warning and carries on. An object nothing
read is listed once, by its own path. Keys set to null are skipped, as is the top-level
`apply_standard_sizing_and_controls`, which is addressed to the caller.

A key that is read counts as used, whatever the builder then does with the value; a value
OpenStudio refuses is caught separately, as above. The tracking lives in the spec itself
(`SpecHash`, a Hash that reports reads through `[]`, `fetch`, `dig`, `key?` and iteration), so
builders read a spec as they would any Hash. Every shipped example is tested to have no unread key.

The schema is held to the same rule: every key it declares is read by a builder.
`test_schema_keys_are_read.rb` generates, for each component type, setpoint manager type and spec
section, specs that set every key the schema declares for it, in enough variants to meet the
conditions builders read under (each enum value, each key alone and absent, both unit systems),
builds them, and fails on a key no build read. A new schema key therefore needs a builder that
reads it. Where the read depends on something a generated spec does not have (a component on the
loop, another key left out), the probe is taught the condition in `schema_key_probe.rb`; the
test's allow list is for the key that cannot be reached that way, and is empty.

## Values that reach the model

A key that is read is not yet a value in the model. A builder can read a key and set a field
EnergyPlus does not use, and a later step can replace what an earlier one set.
`test_spec_readback.rb` checks the outcome: it builds a spec with the shape of a whole
building (plants with a boiler, district heat, chillers and a tower, a VAV and a constant volume
air handler, zones with the usual zone equipment), finds the model object each part of the spec
describes, and compares every value with the field it should have set. `spec_readback.rb` holds
the readers, one per key, each written from what the key means and not from the builder that
applies it: the name of the OpenStudio field, with the unit conversion taken from the key's
suffix. The hours and the season of a [schedule](#schedules) have no field of their own, so each is
read from the schedule at the times it decides: just before and after a day's start and end, and
the days either side of a season's. The test also reads the shipped examples back, and checks the readback itself: every
reader is used, and against a model built from one spec, the same spec with every value changed
has no value left that reads back.

```ruby
rows = SpecReadback.new(model).check(spec)
SpecReadback.dropped(rows)   # values the model does not hold
SpecReadback.unchecked(rows) # keys the readback has no reader for
```

The readback covers about a hundred keys, the ones most buildings set, and reports
any other key as unchecked. It can be run on any spec and the model built from it. Four rules
came out of what it and the runs found:

- **A hot water coil's capacity.** EnergyPlus reads the rated capacity of a `CoilHeatingWater`
  only under the `NominalCapacity` performance input method, where it derives the coil's UA and
  water flow from the capacity at the rated temperatures. Under the object's default method it
  sizes the coil itself and ignores the capacity. `capacity_btuh` or `capacity_w` therefore sets
  that method, and is refused beside `ua_ip`, `ua_si` or a water flow, which EnergyPlus would
  then ignore.
- **A chilled water coil's capacity.** A `CoilCoolingWater` has no capacity field in EnergyPlus:
  it is described by its design flows and temperatures. `capacity_btuh` or `capacity_w` is set
  as the design water flow that carries it at the design water temperature rise: the coil's own
  (`lwt` less `ewt`) when the spec gives both, otherwise the design temperature difference of
  the loop, at 4.186 MJ/m3-K (gpm = Btu/h / (500 x the rise in F)). It is refused beside a
  `water_flow`. The air side is as the spec gives it, or sized. What the runs showed of it:
  - *It sets the most chilled water the coil draws, and does not cap its heat.* Asked for more,
    the EnergyPlus coil takes it at a larger water temperature rise. An air handler coil with
    two thirds outdoor air, stated at 220 kW where its air side was sized to 595 kW, peaked at
    379 kW in a July week (385 kW with no capacity stated), and the week's coil energy fell by
    1 %. Given its air side at a rating point as well, so that EnergyPlus reports its capacity
    as the 220 kW, it still peaked at 345 kW. A coil stated at a ninth of its sized load did
    hold it (31 kW against 64 kW sized).
  - *Far below the sized load, EnergyPlus cannot solve the coil's design.* A capacity of 35 %
    of the load the air side was sized to (100 kW against 283 kW) failed the coil UA
    calculation, which EnergyPlus reports as a severe error and runs on from; 50 % did not, and
    the 37 % above did not either. Giving the coil's `air_flow` with the capacity avoided it.
- **A waterside economizer and the condenser setpoint.** `waterside_economizer` sets the
  condenser loop's setpoint to 42 F (the minimum of a `FollowOutdoorAir` manager, the schedule
  of a `Scheduled` one) so that the tower makes water cold enough to economize with. A spec
  that gives the condenser loop another value there is warned that it is replaced.
- **A name that is taken.** See [Referring to things by name](#referring-to-things-by-name).

The system composers build non-strict, so that a warning in a stock run stays a warning. Their
specs are nonetheless ones a strict build accepts: the composer tests check every build for unread
keys, warnings and schema errors. The one exception is the names some composers give to more than
one object (see [Referring to things by name](#referring-to-things-by-name)): the composer tests
list those names and fail on any other name that is not applied as given.

## Build order

Sections are built in a fixed order, and **a name may only reference something built before it**:

1. `schedules` — [schedules](#schedules) any later section may name
2. `curves` — [performance curves](#curves) any later section may name
3. `plant_loop_info` — primary loops in listed order, then their secondary loops
4. `vrf_info` — variable refrigerant flow condensing units
5. `air_system_info` — air loops
6. `doas_info` — dedicated outdoor air systems
7. `retrofit_info` — [removals, replacements and additions](#retrofits) to the systems the model had
8. `zone_info` — terminals, then zone equipment, then sizing, humidistat, and air paths
9. deferred cross-loop passes declared on plant loops: waterside economizers, two-pipe changeover,
   supply-water-temperature control
10. `ems_info` — EnergyManagementSystem objects
11. `fault_info` — [faults](#steam-and-faults), each recorded on the object it is a fault of

So a cooling coil on an air loop may name the chilled water loop that serves it, but a plant loop
may not name an air loop. Entries within a section are ordered too: a chiller may not name a
condenser loop listed after its own loop. `apply_hvac` validates this and raises naming the
offending path, rather than failing later inside a builder.

The deferred passes are the exception: they run after every loop and zone exists, so a hot water
loop may name the chilled water loop it pairs with even when that loop is listed after it. An
error raised in one names the declaration's path, such as
`plant_loop_info[0].supply_water_temperature_control`.

A `supply_water_temperature_control` needs what its `strategy` is made of, and both the schema and
the build refuse one without it:

- `outdoor_air` (the default) needs `oat_reset` with all four temperatures;
- `zone_demand` needs `zone_names`. Its `oat_reset` is optional: `setpoint_at_oat_low` is the
  highest setpoint and `setpoint_at_oat_high` the lowest (120 F and 80 F on a heating loop by
  default, 70 F and 55 F on any other).

## Units

Every physical quantity is expressed in both IP and SI, distinguished by the key suffix:

```json
{ "supply_temp_f": 180.0 }
{ "supply_temp_c": 82.22 }
```

Supply either. Supplying both is allowed when they agree; when they disagree the factory raises
rather than silently preferring one. The suffixes are `_f`/`_c` (temperature), `_r`/`_k`
(temperature difference), `_cfm`/`_m3s` (air flow), `_cfm_per_ft2`/`_m3s_per_m2` (air flow per floor area), `_gpm`/`_m3s` (water flow), `_inh2o`/`_pa`
(pressure), `_fth2o`/`_pa` (pump head), `_btuh`/`_w` (capacity).

## Referring to things by name

Objects are wired together by name, not by nesting:

- `plant_loop_name`, `hot_water_loop_name`, `chilled_water_loop_name`, `condenser_loop_name` — the
  plant loop a coil or chiller connects to
- `air_loop_name` — the air loop a zone's terminal attaches to (the zone's own, when the name is
  that of [an air system built for each zone of a group](#an-air-system-for-each-zone-of-a-group))
- `cu_name` — the condensing unit a variable refrigerant flow terminal belongs to
- `zone_name`, `control_zone_name`, `master_zone_name`, `zone_names`, and `air_path`'s
  `return_plenum`, `supply_plenum` and `mixing_source` — thermal zones, by name or by
  [zone group](#zone-groups)
- `*_sch_name`, `schedule_name` — [schedules](#schedules)
- a component's curve keys — [curves](#curves) of the spec or of the model
- an EnergyManagementSystem sensor's `keyname`, or its `key_node` for a variable of a node. OpenStudio
  names nodes itself, so `key_node` gives what the node belongs to: a place on an air loop
  (`{ "air_loop_name": "AHU", "node": "return_air" }`; also `outdoor_air`, `mixed_air`,
  `supply_outlet`) or the outlet of a component (`{ "component_name": "Wheel" }`)

A name the spec gives an object (`name`, and the keys that name a part an object makes, such as
a baseboard's `coil_name`) is not always the name the object gets. OpenStudio keeps names unique
by numbering one that is taken, among HVAC components by a component of any type, so the object
would carry a name its spec does not give (`Radiator Coil 1`), and a reference to the name would
find the object that took it first. It also replaces the spaces in the name of an
EnergyManagementSystem object. A strict build refuses such a spec, naming the key and both
names. A normal build carries on, logs it at Info and lists it in `context.renames`: the system
composers reuse some names (a packaged unit's two `No Heat` coils, a setpoint manager name
shared by every loop of a kind), as the methods they replace did, and their models are pinned
to those methods' output. So a composer's spec is one a strict build accepts except for those
names.

The name of a system is held to more than that. Any build, strict or not, refuses a loop, dedicated
outdoor air system or condensing unit whose name is taken in the model. Applying a spec twice would
otherwise build `AHU 1` beside `AHU` and move the zones to it. To change an air loop that is in the
model, give its entry `existing: true`: it then takes `design_info`, `controls`, `oa_control` and
`availability`, and no `supply_components`. It changes what the entry states and leaves the rest. A plant loop's entry takes `existing: true` too, for new temperatures in
`design_info` and setpoint managers in `controls`, which replace the ones the loop has. Either may
select the loops by role in place of naming one (see [Retrofits](#retrofits)). A caller that means to add a second system of the same name can pass
`allow_name_reuse: true`, as the system composers do.

A plant loop, air loop or condensing unit the spec names without declaring is looked up in the
model, which is how a spec can extend a model that already has systems in it. A name found there
is accepted without comment; a name found in neither place is an error naming the reference. A
[selector](#selectors) may stand in place of the name of a plant loop or an air loop.

## Metadata

A spec is written from something: equipment tags, the pages of a report, a row of an inventory.
`metadata` holds that, on the spec itself and on every object it describes that the model has an
object for: a plant loop, an air system, a dedicated outdoor air system, a condensing unit, any
component (at any depth), an air terminal and a fault.

```json
{ "obj_type": "BoilerHotWater", "name": "Boiler 2", "present_but_off": true,
  "metadata": { "tags": ["B-2"], "pages": [14], "note": "abandoned in place, 2019" } }
```

It is an object of any JSON. The creator builds nothing from it and records it on the model
object as the `metadata` additional property, as JSON text (the spec's own on the Building, as
`hvac_metadata`; a fault's with the fault). So what was built can be traced to what it was built
from, and a later step can find an object by what it stands for and not by its name:

```ruby
OpenstudioStandards::HVAC::Metadata.of(boiler)                  # => { "tags" => ["B-2"], "pages" => [14], ... }
OpenstudioStandards::HVAC::Metadata.find(model, 'tags', 'B-2')  # => the objects built from tag B-2
```

Nothing inside `metadata` is a creator key. A `name` in it names nothing, an `obj_type` is not a
component, a loop name is not a reference, and a [zone group](#zone-groups) entry gives each
zone's objects the metadata as written, with no number split and no string renamed. A strict
build counts it as read.

## Schedules

A key that names a schedule takes `AlwaysOn` or `AlwaysOff`, the name of a schedule the model
already holds, or the name of one the spec declares in `schedules`. A name found in none of them
is an error. `schedules` makes two kinds.

**A constant schedule** holds one value:

```json
{ "name": "Minimum OA Fraction", "value": 0.174, "type_limits": "Fractional" }
```

`value_f` and `value_c` give the value as a temperature. `constant_object: true` makes a
`Schedule:Constant` in place of a schedule ruleset, which an EnergyManagementSystem actuator
needs.

**A schedule with a profile** has `hours`, a `season` or both. It holds `value` in those hours of
the days in the season, and `off_value` the rest of the time:

```json
{ "name": "AHU Hours", "type_limits": "OnOff",
  "hours": { "weekday": { "start": 5, "end": 19 }, "saturday": { "start": 9, "end": 13 } } }

{ "name": "Chilled Water Hours",
  "hours": { "weekday": { "start": 6, "end": 18 } },
  "season": { "start_month": 5, "end_month": 10 } }

{ "name": "Hot Water Setpoint", "value_f": 180, "off_value_f": 140, "type_limits": "Temperature",
  "season": { "start_month": 10, "start_day": 15, "end_month": 4, "end_day": 15 } }
```

- **`hours`** gives a `start` and an `end` for `weekday`, `saturday` and `sunday`, in decimal hours
  (17.25 is 5:15pm).
  - A day that is left out is off all day.
  - An `end` at or before the `start` runs past midnight into the next day, whichever day that
    is: weekday hours of 22 to 6 end on Saturday morning, and Monday starts at 22.
  - A `start` of 0 with an `end` of 24 is the whole day.
  - Without `hours`, every hour of every day in the season is on.
- **`season`** runs from `start_month` through `end_month`. `start_day` and `end_day` narrow it;
  without them it starts on the first day of the one and ends on the last day of the other.
  - A start after the end runs over the new year: `start_month` 10 with `end_month` 4 is October
    through April.
  - The season applies by calendar day. A day in it keeps its whole profile, the hours past
    midnight of the day before included, and a day outside it is off.
- **`value`** and **`off_value`** are 1 and 0 when not given, which is an on/off schedule. When
  either is given as a temperature the other has no default, and both are needed.
- **`type_limits`** is optional. Without it OpenStudio gives the schedule the limits of the first
  field it is used in.

The schedule is a schedule ruleset with one rule for each set of days that share hours.

- **Holidays.** The default day is off, and a holiday follows the default day. So a holiday is
  off, in or out of the season.
- **Design days.** The summer and winter design days keep the weekday hours, whatever the
  season, so that sizing sees the equipment run as on a working day. A schedule with no weekday
  hours leaves them off.

A schedule of any other shape (several periods in a day, a value that varies through the hours)
belongs in the model before the spec is applied, and is referenced by name.

## Curves

The performance curves that many components have in common go in `curves`, each with a `name`, and the
components give the name. Each is made once, however many units use it. A curve of the same name and
type that the model has already is used as it is.

```json
"curves": [
  { "name": "HP EIR fFF", "type": "Quadratic", "coefficients": [1.3, -0.5, 0.2], "min_x": 0.5, "max_x": 1.5 },
  { "name": "HP Cap fT", "type": "TableLookup",
    "independent_variables": [
      { "values": [15.6, 21.1, 26.7], "unit_type": "Temperature" },
      { "values": [-17.8, 8.3], "min": -17.8, "max": 8.3, "unit_type": "Temperature" } ],
    "output_values": [0.52, 1.05, 0.50, 1.00, 0.48, 0.95] } ]
```

A curve is given by its `coefficients` or, with the type `TableLookup`, by the points of a table: the
values of each independent variable in ascending order, and an output for every combination of them,
the last variable changing fastest. Both can also be given on a component in place of a name.

The independent variables of every curve given by coefficients have default limits of 0 to 1
(`min_x`, `max_x`, `min_y`, `max_y`), and beyond its limits a curve has the value at the limit. A
function of temperature therefore has to state them. A `Biquadratic` or `Bicubic` curve that leaves
out any of the four gives a warning, which a strict build refuses.

## Air loop availability

`availability` on an `air_system_info` entry says when the loop may run: by a schedule
(`schedule_name`), or by the load of a zone (`on_zone_load`), and how it cycles at night
(`night_cycle`).

```json
{ "name": "Shop Cooler", "zone_group": "Shop",
  "availability": { "on_zone_load": { "load": "Cooling", "control_zone_name": { "zone_group": "Shop" } } } }
```

A loop with a schedule runs whenever the schedule lets it. One whose supply air no thermostat
controls, as a direct evaporative cooler's, would then run all day. `on_zone_load` runs it only while
the zone calls for `Cooling` or `Heating`. The builder writes the energy management system program
that does this, so the spec needs no `ems_info` entry, and one entry serves a zone group: each
zone's loop runs on its own zone's load. The zone must have a thermostat. It does not go with
`schedule_name`, since both decide when the loop runs, nor on a dedicated outdoor air system.

## Plant loop availability

A plant loop runs whenever something on it calls for water. `availability` on a `plant_loop_info`
entry says when it may not: outside the hours of a schedule, in warm weather, in cold weather.

```json
{ "name": "Hot Water Loop",
  "availability": { "schedule_name": "Boiler Hours", "max_oat_f": 65.0 } }
```

- **`schedule_name`** names an on/off [schedule](#schedules): the loop is off while the schedule
  is 0. A boiler or a chiller has no schedule of its own, so this is where plant hours and a
  heating or cooling season go.
- **`max_oat_f`** or **`max_oat_c`** is the outdoor air dry-bulb temperature at and above which
  the loop is off: the warm weather lockout of a heating plant.
- **`min_oat_f`** or **`min_oat_c`** is the temperature at and below which the loop is off: the
  cold weather lockout of a cooling plant.

Any of them can be given alone or together. The loop is off outside either temperature limit and
follows the schedule between them. Limits with `min_oat` at or above `max_oat` would leave the
loop off in all weather, and are refused.

Each key is an availability manager on the loop, and their order matters. EnergyPlus runs a plant
loop's managers in list order and takes the status of the first that gives one. A temperature
limit gives none while the outdoor air is inside it. A scheduled manager gives one at every time
step, on or off, so a manager listed after it is never asked. The limits are therefore listed
before the schedule, and the readback reads a limit only where it takes effect: listed before the
schedule, and sensing the outdoor air.

The same holds for the lockouts of a `two_pipe` changeover, which are added to both loops after
the loops are built: they are listed before a loop's availability schedule. The `zone_demand`
changeover runs each loop from a scheduled manager of its own, and a plant loop can follow only
one, so it is refused on a loop with an availability schedule.

A night cycle is an air loop control. The schema does not take it on a plant loop, and the
builder warns about it.

What `availability` turns off is the whole loop. A district source that keeps hours of its own
beside sources that run all year takes a [schedule of its own](#a-plant-source-with-hours-of-its-own-or-never-run).

## A plant source with hours of its own, or never run

A building may buy chilled water from a neighbor on weekdays in summer and run its own chillers
the rest of the time. `schedule_name` on a plant source says when the source is available. The
sources that take it are the district sources (`DistrictCooling`, `DistrictHeatingWater`,
`DistrictHeatingSteam`), a boiler (`BoilerHotWater`, `BoilerSteam`) and an electric chiller
(`ChillerElectricEIR`):

```json
{ "name": "Chilled Water Loop", "load_distribution_scheme": "SequentialLoad",
  "supply_branches": [
    [{ "obj_type": "DistrictCooling", "name": "Purchased Chilled Water", "schedule_name": "Purchased Chilled Water Hours" }],
    [{ "obj_type": "ChillerElectricEIR", "name": "Chiller" }]
  ] }
```

While the schedule is 0 the source is off and out of the loop's dispatch, so the load goes to
the sources listed after it. While it is above 0 the loop dispatches the source as it would
without a schedule. A [schedule with hours and a season](#schedules) states both in one entry.

A source that is installed and never run (a standby boiler, a chiller abandoned in place) takes
`present_but_off` in place of a schedule:

```json
[{ "obj_type": "BoilerHotWater", "name": "Boiler 2", "capacity_btuh": 500000, "present_but_off": true }]
```

It is built, sized and connected as any source, and the loop never dispatches it: the other
sources take the load. It differs from leaving the equipment out in that the model holds it,
with what the spec says of it, for a measure that puts it back in service or replaces it.
`present_but_off` and `schedule_name` together are refused.

A plant source has no availability schedule in EnergyPlus, so the creator builds what does
this: an EnergyManagementSystem program on the supervisory actuator of the plant component,
named after the source (`ems_Purchased_Chilled_Water_hours`). Three things about it were
settled by running it, and the readback reads the key only from a program that has them:

- **The program is called inside the HVAC iteration loop.** EnergyPlus clears a plant
  component's override at the start of every HVAC time step. A program called before the loop
  (`BeginTimestepBeforePredictor`, `AfterPredictorBeforeHVACManagers`) sets an override that is
  gone when the plant is simulated, and the source runs at all hours.
- **The program releases the source with `Null`, not 1.** A value above 0 loads the source to
  that fraction of its capacity and keeps it out of the dispatch. A district cooling source
  set to 1 delivered nothing at any hour.
- **The source's capacity fraction schedule is not used.** With a fraction of 0 EnergyPlus still
  hands the source its nominal capacity of the load first. The source delivers none of it, and
  the next source sees only the load beyond that capacity: a 40 kW load on a 100 kW district
  source listed before a chiller left the loop at 17 C against a setpoint of 6.7 C.

An `ems_info` program written by hand for the same purpose needs the first two as well. The
program of a source that is never run (`ems_Boiler_2_off`) is called at the same point and
sets the actuator to 0 and nothing else.

Each kind of source was run in EnergyPlus under a constant load beside a second source: a
district source, a boiler and a chiller with hours, and a boiler and a chiller that are never
run (`test_integration_source_schedule.rb`, `test_integration_plant_dispatch.rb`). A heat pump,
a cooling tower or another source takes neither key: the build warns for a `schedule_name` and
refuses `present_but_off`. If every source of a loop keeps the same hours, they are the loop's
[availability](#plant-loop-availability).

## Plant operation schemes

A plant loop offers every source at every load, and its `load_distribution_scheme` shares the
load between them. `operation_schemes` says which sources are offered when: the staging an
operator or a control sequence describes.

```json
{ "name": "Chilled Water Loop", "load_distribution_scheme": "SequentialLoad",
  "operation_schemes": [
    { "type": "cooling_load",
      "ranges": [ { "upper_limit_btuh": 1200000, "equipment": ["Chiller 1"] },
                  { "equipment": ["Chiller 1", "Chiller 2"] } ] } ] }
```

| `type` | Ranges are of | A range's limit |
|---|---|---|
| `cooling_load`, `heating_load` | the load on the loop | `upper_limit_btuh` / `upper_limit_w` |
| `outdoor_dry_bulb`, `outdoor_wet_bulb` | the outdoor air temperature | `upper_limit_f` / `upper_limit_c` |

- **Ranges** are listed from the lowest up. Each runs from the upper limit of the one before it
  (zero load, or the coldest outdoor air, for the first) to its own. Only the last may leave its
  limit out, and then has none. Above the last limit given, and in a range whose `equipment` is
  empty, nothing is offered.
- **Equipment** is the names of the loop's supply components, in the order the loop loads them.
  The `load_distribution_scheme` shares the load between the equipment of the range the loop is
  in.
- **A loop that states a scheme has only the schemes it states.** A source no range lists never
  runs. A loop takes one `cooling_load` scheme, one `heating_load` scheme and one outdoor air
  scheme, each with an optional `schedule_name` for when it applies.
- A steam loop takes them too: its boilers are staged as the hot water boilers that stand in
  for them, and the EnergyPlus input lists the steam boilers.

Two chillers staged by load and two boilers picked by outdoor air temperature were run in
EnergyPlus (`test_integration_plant_dispatch.rb`): in each hour the source the range names
carried the load and the other carried none. Not run: a wet-bulb scheme, a scheme with a
schedule, a range with no equipment, and a load scheme beside an outdoor air scheme on one loop.

## Steam and faults

OpenStudio cannot hold a steam system or an EnergyPlus fault. It has a steam boiler and a steam
fluid, and no steam coil, steam radiator, steam pipe or condensate pump; a loop given the steam
fluid is written with water pipes and a water pump, and EnergyPlus refuses it. It has none of
EnergyPlus's `FaultModel` objects.

A spec states both all the same. The model carries them, and they are written into the
EnergyPlus input after forward translation:

```ruby
workspace = OpenStudio::EnergyPlus::ForwardTranslator.new.translateModel(model)
OpenstudioStandards::HVAC::EnergyPlusObjects.apply(model, workspace)
```

In a workflow an EnergyPlus measure makes that call with `runner.lastOpenStudioModel`. A model
that is run without it runs as a hot water equivalent, with no fault objects.

### A steam loop

```json
{ "name": "Steam Loop", "fluid_type": "Steam",
  "design_info": { "loop_type": "Steam", "supply_temp_f": 222.0 },
  "supply_branches": [[{ "obj_type": "BoilerSteam", "name": "B-01", "eff": 0.805,
                         "capacity_btuh": 4432000.0, "max_operating_pressure_psig": 4.0 }]] }
```

- `supply_temp` is the steam temperature (100 C when absent): 222 F is saturated steam at
  3 psig. The loop is held at it, so it takes no `controls`, and no loop temperature limits.
- Its sources are `BoilerSteam` and `DistrictHeatingSteam`. What it serves names it:
  `CoilHeatingSteam` by `plant_loop_name`, on an air loop or as a terminal's reheat coil, and
  `ZoneHVACBaseboardRadiantConvectiveSteam`, a steam radiator, by `steam_loop_name`.
- A pump it lists is its condensate pump. A loop that lists none is given one, at 10 ft.
- A boiler's `max_operating_pressure` (8.5 psig when absent) must not be below the pressure of
  saturated steam at the steam temperature: the build refuses the pair, which EnergyPlus would
  report as a severe error at every time step. Its fuel use is the load over `eff`, divided by
  `fuel_use_plr_coefficients` c1 + c2 PLR + c3 PLR², 1, 0, 0 by default.

**In the model a steam loop is a hot water loop that stands in for it**, at 180 F with a 20 F
difference: a hot water boiler for a steam boiler, a hot water coil for a steam coil, a
convective water baseboard for a radiator, district hot water for district steam. Each carries
the additional property `energyplus_stand_in`, JSON text with what it `becomes` and the values
only the EnergyPlus object has:

```json
{ "becomes": "Boiler:Steam", "max_operating_pressure_pa": 128900.0 }
```

The EnergyPlus input takes, in their place, a `PlantLoop` with the steam fluid and one scheduled
setpoint at the steam temperature, `Boiler:Steam`, `DistrictHeating:Steam`, `Coil:Heating:Steam`,
`ZoneHVAC:Baseboard:RadiantConvective:Steam`, `Pipe:Adiabatic:Steam` and
`Pump:VariableSpeed:Condensate`.

- What a stand-in shares with its steam object (fuel, efficiency, capacity, part load ratios,
  schedules) is read from the EnergyPlus input, not from the tag. A measure that changes the
  stand-in after the build changes the steam object.
- A steam coil on an air loop holds the temperature its stand-in's water coil controller held,
  at the node that controller sensed. In a terminal or a zone unit it follows the zone load.
- A radiator's `fraction_radiant` is 0 by default, as its stand-in is all convective. With one,
  what does not fall on people is spread over the surfaces of the zone by area.
- A steam object that is not on a steam loop, and a hot water object on a steam loop, are
  reported, and stop a strict build.

In a January week of a two story office with a steam boiler, a preheat coil, reheat coils and
radiators, the steam input burned 4 % more gas than the stand-in: the condensate returns colder
than the boiler makes it (`loop_subcooling`, 20 K by default).

### Faults

```json
"fault_info": [
  { "fault_id": "F-07", "fault_type": "FaultModel:TemperatureSensorOffset:OutdoorAir",
    "target_name": "AHU-1", "temperature_offset_r": 5.0 },
  { "fault_id": "F-09", "fault_type": "FaultModel:ThermostatOffset",
    "zone_group": "Office", "temperature_offset_k": -1.5, "severity_schedule_name": "Occupied Hours" },
  { "fault_id": "F-11", "fault_type": "FaultModel:Fouling:Coil",
    "target_name": "AHU-1 Heating Coil", "ua_fouled_si": 3000.0 }
]
```

| `fault_type` | What it is on | Magnitude |
|---|---|---|
| `FaultModel:TemperatureSensorOffset:OutdoorAir`, `:ReturnAir` | `target_name`: the air system | `temperature_offset` |
| `FaultModel:HumiditySensorOffset:OutdoorAir` | `target_name`: the air system | `humidity_ratio_offset_kgpkg` |
| `FaultModel:EnthalpySensorOffset:OutdoorAir`, `:ReturnAir` | `target_name`: the air system | `enthalpy_offset` |
| `FaultModel:TemperatureSensorOffset:CoilSupplyAir` | `target_name`: the coil | `temperature_offset` |
| `FaultModel:TemperatureSensorOffset:ChillerSupplyWater` | `target_name`: the chiller | `temperature_offset` |
| `FaultModel:TemperatureSensorOffset:CondenserSupplyWater` | `target_name`: the tower | `temperature_offset` |
| `FaultModel:ThermostatOffset` | `zone_name` or `zone_group` | `temperature_offset` |
| `FaultModel:HumidistatOffset` | `zone_name` or `zone_group` | `humidity_offset_percent` |
| `FaultModel:Fouling:Boiler`, `:Chiller`, `:EvaporativeCooler` | `target_name`: the component | `fouling_factor` |
| `FaultModel:Fouling:CoolingTower` | `target_name`: the tower | `ua_reduction_factor` |
| `FaultModel:Fouling:Coil` | `target_name`: a water coil | `ua_fouled`, or fouling factors and a surface area |

- An offset is the reading minus the true value. `availability_schedule_name` and
  `severity_schedule_name` are optional; a schedule only a fault names is translated.
- A fault on the controls of a zone group is one fault for each zone, named for the zone.
- A fault is recorded on the object it is a fault of, in the additional property
  `energyplus_faults`: JSON text, a list with one entry per fault, each with its `fault_type`,
  `name`, `fault_id` and its `fields` by EnergyPlus field name in SI units.
- EnergyPlus's own limits apply, and a strict build stops on them: boiler fouling takes a hot
  water boiler (not a steam one), coil fouling a water coil, and the tower fault a single speed,
  two speed or variable speed Merkel tower.
- `FaultModel:Fouling:AirFilter` is not offered. It needs a curve of the fan's pressure rise.

An `ems_info` entry that models a fault takes a `fault_id` too, recorded on each of its programs.
`EnergyPlusObjects.apply(model, workspace, faults: false)` leaves every fault out, and
`exclude_fault_ids: ['F-07']` those listed: their fault objects are not written, and the
programs that carry the id are removed. That is the building with the fault corrected, from the
same model.

## Zone groups

The geometry that zones a building names the zones itself (`Zone Story B1 Office`) and tags each
with the zone group it belongs to, as the `zone_group` additional property of the thermal zone. A
spec written before the geometry exists cannot know the zone names, and equipment described for
"the offices" would have to be repeated for every office zone. So a spec may select zones by their
group in place of naming them.

### One entry for the zones of a group

A `zone_info` entry carries `zone_group` in place of `zone_name`, and is built once for each zone
that carries the group:

```json
{ "zone_group": "Office", "air_loop_name": "Office AHU",
  "air_terminal_info": { "air_terminal_type": "AirTerminalSingleDuctVAVNoReheat" },
  "zone_equipment": [ { "obj_type": "FanZoneExhaust", "name": "Office Exhaust EF-1/2/3",
                        "max_airflow_cfm": 2600.0, "pressure_rise_inh2o": 0.5 } ] }
```

- **Stories.** `stories` keeps only the zones on the named building stories and `stories_exclude`
  drops them, by `BuildingStory` name (`"Story B1"`). A zone is on a story when one of its spaces
  is. Equipment that differs by story gets one entry per case: one with `"stories": ["Story B1"]`
  and one with `"stories_exclude": ["Story B1"]`.
- **Names.** The name of every object the entry makes gets ` - <zone name>` appended, so each
  zone's objects have names of their own: `name` at any depth (the terminal, each unit, its fans
  and coils, a curve), `coil_name`, `heating_coil_name`, `cooling_coil_name` and `controller_name`.
  An inlet mixer's `unit_name` follows the unit it names. Names that refer to something else
  (loops, schedules, condensing units, zones) are kept.
- **Quantities.** The entry describes the group, so its absolute quantities are the group's and
  each zone gets a share. `quantities` says what they are the total of:

  | `quantities` | A quantity is | A zone gets |
  |---|---|---|
  | `group_total` (default) | the total for the whole group, whichever zones the entry selects | its floor area share of the whole group |
  | `selection_total` | the total for the zones this entry selects | its floor area share of those zones |
  | `per_zone` | the value of each zone | the value as written |

  With `group_total`, two entries for different stories of one group that both state the group's
  2,600 cfm of exhaust add up to 2,600 cfm. Use `selection_total` for equipment that belongs to the
  selected stories alone (the basement's fan coils).

**What is split.** An absolute quantity is an air or water flow, a capacity or a power:

| Split between the zones | Given to each zone as written |
|---|---|
| keys ending `_cfm`, `_m3s`, `_gpm`, `_btuh`, `_w`, `_bhp` | rates, which have `_per_` in the key: `w_per_cfm`, `w_per_gpm`, `flow_per_area_m3s`, `vent_per_occupant_m3s` |
| a coil's `ua_ip` and `ua_si` | temperatures, temperature differences, pressures and pump head |
| `capacity_gj` | efficiencies, COPs, fractions, ratios, priorities |
| | counts and lengths: `num_beams`, `beam_len_*`, `circuit_length_m` (give one zone's value, or leave them to be sized) |

Both units of a quantity are split when both are given. A value left out is autosized per zone, as
in any entry.

**Floor area and multipliers.** A share is the zone's floor area over the total floor area. A zone
with a multiplier stands for that many zones: its floor area counts that many times in the total,
and its objects get the share of one of them, because EnergyPlus multiplies a zone's equipment
with the zone. A 600 cfm fan stated for three office zones of 100, 200 (multiplier 2) and 100 m2
becomes fans of 100, 200 and 100 cfm, which the simulation runs as 600 cfm. A group with no floor
area is shared equally.

### A zone group in place of a zone name

Every other key that names a zone takes a selector object in place of the name, with the same
`zone_group`, `stories` and `stories_exclude`:

```json
"air_path": { "return_plenum": { "zone_group": "Plenum" } }
"supply_water_temperature_control": { "strategy": "zone_demand", "zone_names": [ { "zone_group": "Office" }, "Lobby" ] }
"control_zone_name": { "zone_group": "Lobby", "stories": ["Story ground"] }
```

- In a list of zones (`zone_names`) a selector stands for every zone it selects.
- Where one zone is meant (`control_zone_name`, `master_zone_name`, `return_plenum`,
  `supply_plenum`, `mixing_source`) the selector must select one zone, and is refused with the
  zones it selects when it does not.
- In a zone's own `air_path`, a selector that selects several zones means the one on that zone's
  story: `"return_plenum": { "zone_group": "Plenum" }` in an entry for the offices gives each
  office the plenum of its story.

### An air system for each zone of a group

Single zone equipment that is an air system (rooftop units, one to a zone) is one
`air_system_info` entry with `zone_group`. It is built once for each zone the group selects, for
that zone alone, and a `zone_info` entry that gives its name as `air_loop_name` puts each zone
on its own system:

```json
"air_system_info": [
  { "name": "RTU", "zone_group": "rtu_served", "quantities": "per_zone",
    "supply_components": [
      { "obj_type": "CoilCoolingDXSingleSpeed", "name": "RTU DX", "rated_capacity_btuh": 60000 },
      { "obj_type": "CoilHeatingGas", "name": "RTU Furnace" },
      { "obj_type": "FanConstantVolume", "name": "RTU Fan" } ],
    "controls": [ { "spm_type": "SingleZoneReheat", "control_zone_name": { "zone_group": "rtu_served" } } ] } ],
"zone_info": [
  { "zone_group": "rtu_served", "air_loop_name": "RTU",
    "air_terminal_info": { "air_terminal_type": "AirTerminalSingleDuctConstantVolumeNoReheat" } } ]
```

- **Names.** A zone's system is `<name> - <zone name>` (`RTU - Zone Story 1 rtu_served`), and
  the name of every object the entry makes gets the same ending: `name` at any depth, a
  baseboard's or a radiant system's coil names, `controller_name` and `controller_mv_name`. A
  setpoint manager's `spm_node` or `reference_node` follows the component it names when the
  entry makes that component, and is kept when it names a type or something else.
- **Zones, stories and quantities** are a zone entry's: `stories`, `stories_exclude` and
  `quantities`, with the same split of absolute quantities by floor area. A spec that gives
  each unit's size uses `per_zone`; one that gives the total of twelve units uses the default.
- **The system's own zone.** A key that names one zone (`control_zone_name`) and gives a
  selector that selects the system's zone means that zone: of the zones of the group, a zone's
  system is controlled from its own. A zone name, or a selector of another zone, is kept.
- **The zone entry.** `air_loop_name` that is the entry's name is the zone's own system, in a
  zone group entry and in one that names its zone. A zone the entry built no system for is
  refused. Anything else that names an air loop (a dedicated outdoor air system's `air_loops`, a
  fault's `target_name`, an `ems_info` object) names one system, by its full name.
- `existing` with `zone_group` is refused: an existing air loop is found by its name.

The two story office with a rooftop unit to each zone was run in EnergyPlus for a July week
(`test_integration_air_system_per_zone.rb`): every zone is cooled by its own unit and held.

### What is refused

Each of these raises, naming the `zone_info` entry: a group no zone carries (the message lists the
groups the model has), a story the model does not have (it lists the stories), story filters that
leave no zone, an entry with both `zone_name` and `zone_group`, and `stories`, `stories_exclude` or
`quantities` on an entry that names its zone. A `zone_name` that is not a zone and is the name of
a zone group says so. Nothing stops two entries from selecting the same zone, as nothing stops two
entries naming it.

A key of a zone group entry counts as read when the build of any of its zones read it, and an
unread key is reported once, at the entry's path.

### The spec with zone names

`OpenstudioStandards::HVAC.resolve_zone_groups(model, spec)` returns the spec `apply_hvac` builds
from one with selectors: every zone group entry of `zone_info` and of `air_system_info` replaced
by its per-zone entries, with the names and the shares they are built with, and every other
selector by a zone name. It is a plain spec
that holds zone names only, and applying it builds the same model. Use it to see what an entry
stands for in a given building, or to hand a tool a spec that needs no zone groups.

```ruby
resolved = OpenstudioStandards::HVAC.resolve_zone_groups(model, spec)
File.write('resolved_hvac_spec.json', JSON.pretty_generate(resolved))
```

## Retrofits

`retrofit_info` changes the systems a model already has. A measure that does this in Ruby finds them
by name ("Hot Water Loop") or by searching for types of equipment. An operation here selects them
by what they are, so that one spec fits every building that has such a system:

```json
"retrofit_info": [
  { "operation": "replace",
    "select": { "what": "component", "role": "boiler", "of": { "what": "plant_loop", "role": "hot_water" } },
    "with": { "obj_type": "BoilerHotWater", "fuel_type": "NaturalGas", "type": "Condensing", "eff": 0.95 } } ]
```

| `operation` | Selects | Does |
|---|---|---|
| `remove` | air loops, plant loops, components | Takes them out, with what OpenStudio would leave behind: the coils of an air loop that are on a plant loop too, the availability managers of a loop, the chiller of a chilled water loop |
| `replace` | components | Puts `with` in the place of each: at the same point of a loop, in the same unit, as the terminal of the same zone, at the same rank of a zone's equipment |
| `add_to` | air loops, plant loops, zones | Adds components with the keys a new loop or a `zone_info` entry gives them with |
| `change` | components, spaces | Gives them the [settings](#changing-settings) of `set` and leaves everything else about them as it is |

### Roles

A role says what a system is in the building.

- Air loops: `doas`, `single_zone_packaged`, `single_zone_central`, `multizone_packaged_vav`,
  `multizone_central_vav`, `multizone_constant_volume`, `dual_duct`, `recirculating` (no outdoor air
  system) and `evaporative_cooler`.
- Plant loops: `hot_water`, `chilled_water`, `condenser_water`, `heat_pump`, `ground`,
  `service_water_heating`, `steam` and `intermediate`.
- Components: `boiler`, `chiller`, `pump`, `fan`, `heating_coil`, `cooling_coil`, `air_terminal`,
  `zone_equipment` and the others the schema lists.

A loop has the role its equipment gives it, so models made by any version of any program have roles,
and a loop whose cooling coil is exchanged changes role with it. A loop entry may state a `role` that
its equipment would not show. The loop between water to water heat pumps and the hot water loop looks
like a hot water loop, so its entry gives `"role": "intermediate"`. A role that is stated is kept on
the loop and wins from then on.

```ruby
OpenstudioStandards::HVAC.air_loop_role(air_loop)     # => "multizone_central_vav"
OpenstudioStandards::HVAC.plant_loop_role(plant_loop) # => "hot_water"
```

### Selectors

A selector is an object with `what` (`air_loop`, `plant_loop`, `zone`, `space` or `component`) and any of:

| Key | On | Selects what |
|---|---|---|
| `role` | loops, components | has the role |
| `type` | components | is of the type, as `obj_type` or `air_terminal_type` gives it |
| `metadata` | all | has the [metadata](#metadata): `{ "tags": "B-2" }` |
| `name` | all | has the name |
| `of` | components, zones, spaces | is on a loop, or in a zone, of another selector. The parts of a unit and of a terminal count |
| `space_type` | spaces | is of the space type, by its name or its standards space type |
| `side` | components | is on the `supply` or the `demand` side of the plant loop in `of` |
| `serves` | air loops | serves a zone of another selector |
| `zone_group`, `stories`, `stories_exclude` | zones | is in the [zone group](#zone-groups) |

An object has to fit every key. A key that takes a list is met by any one of its values. Ruby code
can select in the same way, and gets the model objects:

```ruby
OpenstudioStandards::HVAC.select_hvac(model, what: 'air_loop', role: 'doas')
```

A selector can also stand for the name of a loop, as in
`"hot_water_loop_name": { "role": "hot_water" }`, where it has to select one. An `existing: true`
entry takes `select` in place of `name` and changes every loop it selects. With `autosize_flows: true`
a plant loop's entry also autosizes the loop's flow, its pumps and the coils it serves, as is needed
once it has another `supply_temp`. With `autosize: true` an air loop's entry autosizes the loop's design
air flow, the design outdoor air flow and both design capacities of its system sizing, and its
terminals, as is needed once it serves its zones with another air flow, such as outdoor air alone.
The outdoor air controller, the fans, the coils and unitary systems keep their sizes. A terminal is
autosized as a whole, so one with variable volume or a fan loses the fractions it has too: the
minimum air flow and the maximum flow during reheat, or the minimum primary air flow and the
"fan on" flow. They become autosized, and are to be set again where they matter.

Selectors see the model as it was before the build, so what an operation selects does not depend on
where it stands in the list, or on what the spec adds. What a spec adds is referred to by name.

### What an operation builds

- **Several at once.** When more than one object is selected, `with` or what `add_to` adds is built
  for each, and each name gets ` - <zone or loop name>` appended. Quantities are used as written
  and are not split.
- **One for several.** `one_per: loop` puts `with` in the place of all the components selected on a
  loop: one heat exchanger for three boilers, one unitary system for a fan and two coils.
- **Keeping parts.** `keep: ["heating_coil"]` moves the old unit's heating coil to the new unit as it
  is, with its size, its curves and, for a water coil, its place on the plant loop. `cooling_coil`,
  `supplemental_heating_coil` and `supply_fan` go the same way. This is between unitary systems. The
  new unit's `components` leave out what is kept, and a backup coil among them needs
  `role: supplemental`, as it is otherwise taken for the heating coil.
- **A list.** On the supply side of a plant loop, the first of a list goes in the old one's place and
  each other on a branch beside it. On an air stream they follow each other in airflow order.
- **Name.** The new component has the old one's name unless `with` gives one.
- **Place.** The setpoint managers at the outlet of the old component stay, and an operation scheme
  that offered it offers the new one. In an air loop `add_to` puts `supply_components` at the outlet,
  or next to the component that `before` or `after` selects. `oa_components` go on the outdoor air
  stream in listed order, from the outdoor air inwards. In a plant loop `supply_components` with `before` or
  `after` go on the branch of the supply component that selects, in series with it: a heat exchanger `before` a
  boiler preheats its water. `supply_branches` get branches of their own. A loop with an operation scheme runs
  only the equipment the scheme lists, so equipment added to it is a warning. Pipes, pumps and a heat exchanger
  whose `control_type` is not one of the `OperationScheme` ones run without a scheme.
- **What follows.** An EnergyManagementSystem program that used a removed object is removed with a
  warning. A loop left with load and no source, and a zone left with no equipment, are warnings too,
  which a strict build refuses.
- **In use.** A plant loop that still serves something is not removed. `only_unused: true` removes
  only the loops that serve nothing, and those that serve nothing once the others are gone.
- **Not there.** An operation that selects nothing is an error, which lists what there is to select.
  Give `optional: true` for one that some buildings have no use for.

- **Older models.** The connections of a model from an older version of OpenStudio can hold outdated
  port numbers, and a component inserted beside one of those ends up off the loop. This is so for
  boilers and air loops from before 3.0, two-speed DX coils from before 3.7 and energy recovery wheels
  from before 3.9. Every build corrects the numbers first. Ruby code that inserts components itself
  can call `OpenstudioStandards::HVAC::ConnectionPorts.correct(model)`.

### Changing settings

`replace` puts a new component in, which has none of the sizes, names or connections of the old one.
An upgrade that keeps the equipment where it is, as most measures model it, uses `change`:

```json
"retrofit_info": [
  { "operation": "change",
    "select": { "what": "component", "type": "ChillerElectricEIR", "of": { "what": "plant_loop", "role": "chilled_water" } },
    "set": { "obj_type": "ChillerElectricEIR", "cop": 6.83, "leaving_chw_temp_c": 6.67, "entering_cw_temp_c": 29.4,
             "eir_fplr": { "type": "Quadratic", "name": "New EIR fPLR", "coefficients": [0.18, 0.25, 0.57] } } },
  { "operation": "change",
    "select": { "what": "space", "space_type": "OpenOffice" },
    "set": { "outdoor_air": { "method": "Sum", "per_person_cfm": 5.0, "per_area_cfm_per_ft2": 0.06 } } } ]
```

- **Components.** `set` has the keys the component has where it is built, with its `obj_type`, which all
  that is selected has to be of. Boilers, chillers, pumps, headered pumps, cooling towers, hot water
  coils, air to air heat exchangers (all but their effectiveness) and variable volume fans
  (`FanVariableVolume`) can be changed; another type is an error that says to
  replace it. A key that says what a component is called or where it is (`name`, `condenser_loop_name`,
  `plant_loop_name`) is refused.
- **Sizes.** A component keeps the sizes it has. `"autosize": true` beside `set` autosizes them all first,
  so that the next sizing run finds each size `set` does not state. A size an earlier spec or entry
  stated is then no longer kept by a standard. EnergyPlus cannot size a cooling tower that is given by
  its nominal capacity, so a single or two speed tower goes back to the air flow and the UA a new one has.
  A hot water coil is given by its capacity, or by its water flow and UA: stating either kind on a coil
  that has the other changes which one EnergyPlus reads. The fractions, ratios and sizing factors of
  these components stay. Air terminals, which lose fractions when they are autosized, cannot be
  changed this way; `"autosize": true` on the entry of an air loop autosizes them.
- **Curves.** A curve in `set` (`eff_curve` of a boiler, `eir_ft` of a chiller) is made once, and all the
  components that are changed have it.
- **Spaces.** `outdoor_air` is the outdoor air a space is to have (DesignSpecificationOutdoorAir). Spaces
  usually share that object. It is changed itself when all the spaces that use it are selected.
  Otherwise the selected ones get a changed copy, and the others keep what they have.
- **Loops.** The settings of a loop are changed with an entry with `existing: true` in its own section.
  Demand controlled ventilation on an air loop is
  `"oa_control": { "ventilation": { "dcv": true, "min_oa_flow_cfm": 0, "controller_mv_sch_name": "AlwaysOn" } }`.
  An economizer is `"oa_control": { "economizer": { "type": "DifferentialEnthalpy", "max_db_f": 75, "reset_max_enthalpy": true } }`.
  A controller keeps the limits it had, so one that the new type should not have is cleared with `reset_min_db`,
  `reset_max_db`, `reset_max_enthalpy` or `reset_max_dewpoint`.

ComStock's `upgrade_hvac_chiller`, `upgrade_hvac_dcv` and `upgrade_hvac_add_heat_pump_rtu` measures are
written this way. Each reads the model, writes the spec of what it changes, and applies it.

What a failed build has removed cannot be put back, so a spec with `retrofit_info` is first built in
a copy of the model. If it fails there, the model has not been touched. That builds everything twice,
so a caller that gives the model up when the build fails can pass `trial: false`. The error is raised
all the same, but it is the first one only, and the model is left partly changed. ComStock's measures
do this, since a measure that fails stops the workflow. `context.retrofits` and
`check_hvac_spec(model, spec)[:retrofits]` list for each operation what it selected, removed and
added, which shows what a retrofit would do to a building before it is done.

The example [`retrofit/hydronic_gshp.json`](../lib/openstudio-standards/hvac/creator/examples/retrofit/hydronic_gshp.json)
replaces boilers and chillers with water to water heat pumps on a ground loop. It says nothing about
the performance curves or the number of the heat pumps, which a measure would fill in. A second spec
replaces the temperature source with a `GroundHeatExchangerVertical` once an annual run has given its loads.

## Topology

A plant loop's supply side is described as branches:

```json
"supply_inlet_components": [ { "obj_type": "PumpVariableSpeed", "pump_head_fth2o": 60.0 } ],
"supply_branches": [
  [ { "obj_type": "BoilerHotWater", "name": "Boiler 1" } ],
  [ { "obj_type": "BoilerHotWater", "name": "Boiler 2" } ]
]
```

`supply_inlet_components` are placed in series from the loop inlet. Each entry in `supply_branches`
is one parallel branch, and the components within a branch are placed in series along it. Air loops
follow the same idea: `supply_components` are placed in airflow order, inlet-most first.

Loops carry the conventional adiabatic bypass and outlet pipes by default; `loop_pipes: false` opts
out. A loop that opts out can have pipes of its own, each a `PipeAdiabatic`: alone on an entry of `supply_branches` or
in `demand_components` it is a bypass.

## Components and setpoint managers

A component is an object with an `obj_type` naming an OpenStudio class; a setpoint manager has an
`spm_type`. Every value either enum accepts has a builder — the test suite asserts the schema and
the registries agree, in both directions.

Each component type has one builder, which builds the object from its spec and returns it
disconnected; the system sections place it. The builder lives in the component's own file under
`hvac/components/`, beside the methods that query that component.

A component may carry a `preset`, which selects a packaged set of performance data rather than
spelling out coefficients. The preset applies first and every explicit key in the spec applies on
top of it, a fan's pressure rise included (`pressure_rise_override_*` is an older name of
`pressure_rise_*`). The schema lists the preset names of each component type that takes one. The
packaged presets are data under `hvac/components/data/`:

| File | Presets for |
| --- | --- |
| `fans.json` | Fans; the preset also selects the fan class. Also the named fan power curves a fan's `curve_type` selects |
| `coil_presets.json` | Single- and two-speed DX coils, DX heating coils, water-to-air heat pump coils |
| `vrf_presets.json` | The VRF condensing unit, named by `curve_type` in `vrf_info` |
| `curve_sets.json` | Named curve sets, selected by `curve_type` (below) |

A fan's part-load power comes from a named curve in `fans.json`, selected by `curve_type`
(`"Multi Zone VAV with Static Pressure Setpoint Reset"`, `"Single Zone VAV"`, `"VSD"`,
`"advanced_rtu_vfd"`, and so on; the schema lists them). Each curve is fan power fraction as a
cubic or quartic in flow fraction, with the flow fraction below which power stops falling. A
`FanVariableVolume` takes the curve as its power coefficients. A `FanSystemModel` takes it as its
electric power curve and becomes continuously variable, so `curve_type` cannot be combined with
discrete speeds. A fan preset names its curve in the data.

Some curves share coefficients and differ only in the minimum flow fraction: `"VSDGoodSpReset"`
has the coefficients of `"Multi Zone VAV with Static Pressure Setpoint Reset"` with a minimum of
0.342 rather than 0.1. The descriptive names are the ones the fan presets and the system creators
use.

A `curve_type` selects a packaged set of curves and nothing else: a preset carries field values
as well (a rated COP, defrost settings), a curve set does not. It is applied after a preset, whose
curves it replaces, and before the curve keys of the spec itself, which override it. Every curve
in a set is named and shared, so the components that take one set use one curve object.

| Component | `curve_type` gives | Sets |
| --- | --- | --- |
| `ChillerElectricEIR` | Capacity and EIR of temperature, EIR of part load ratio | `AirScroll`, `AirScrew`, `AirRecip`, `WaterPosDispA` |
| `CoilCoolingDXSingleSpeed` | The coil's five curves | `Default`, `Carrier_stage1` to `Carrier_stage3`, `Daikin 17`, `Daikin VRV REYQ` |
| `CoilHeatingDXSingleSpeed` | The coil's five curves | `Daikin VRV REYQ` |
| `CoilCoolingDXTwoSpeed` | The five high speed curves and the two low speed curves of temperature | `Default` |
| `CoilCoolingDXVariableSpeed` | The part load fraction curve and each speed's four curves | `Daikin Rebel` (four speeds), `Carrier WeatherExpert` (three) |
| `CoilCoolingWaterToAirHeatPump`, `CoilHeatingWaterToAirHeatPump` | Capacity and power curves | `Default`, `EPlus Example 1` |
| `HeatPumpPlantLoopEIRCooling`, `...Heating` | Capacity and EIR of temperature, EIR of part load ratio | none packaged |
| `HeatPumpWaterToWaterEquationFitCooling`, `...Heating` | Capacity and compressor power curves | none packaged |

A variable-speed set holds the curves of a unit with a given number of speeds, so the coil's
`speeds` must have that many. For the VRF condensing unit `curve_type` names a preset: `default`
(also `Daikin`), `Daikin TRACE REYQ` and `WC_Daikin`, the last two with one curve of temperature
for the whole operating range and so no boundary or high-temperature curves.

The curves of a VRF condensing unit can also be given one by one in `vrf_info`: `cooling_cap_ft` and
`cooling_eir_ft` of temperature, `cooling_eir_fplr` of part load ratio, `cooling_cap_fcr` of the
combination ratio, `cooling_plf_fplr` for cycling, the same for heating, and `defrost_eir_ft`. A
unit's data have either one curve for all outdoor temperatures, or one for low and one for high
ones with a boundary curve that tells where the second takes over. `cooling_cap_ft` alone is the
former, and removes the preset's other two; `cooling_cap_ft_boundary` and `cooling_cap_ft_high` go
with it for the latter, and are refused without it. The same goes for `cooling_eir_fplr` and
`cooling_eir_fplr_high`, for part load ratios above 1. The operating limits (`min_oa_temp_*`,
`max_oa_temp_*`, `min_plr`), what happens at a change to heat recovery (`heat_recovery_transition`)
and the size of the refrigerant pipes (`equivalent_pipe_length_*`, and `vertical_pipe_height_*`, which
is negative for a unit above its terminals) have keys as well. A terminal takes a `supplemental_heating_coil`.

Not every set is packaged: a type may have an empty `sets` object in `curve_sets.json`, to which
sets can be added. A `curve_type` the data does not hold for the component's type logs a warning
and the component keeps its default curves, the constructor's or a preset's (a strict build
refuses the spec, as it does for any warning). A preset name the data does not list builds the
type's default set and logs a warning too, so a mistyped name is visible either way.
Performance curves can also be given directly:

```json
"fan_power_ratio_curve": {
  "type": "Cubic",
  "coefficients": [0.33162901, -0.88567609, 0.60556507, 0.9484823],
  "min_x": 0.0, "max_x": 1.0
}
```

By default a setpoint manager is placed on its loop's supply outlet node. `spm_node` places it
elsewhere, naming the component whose outlet it should sit on. That goes for one listed among an air
loop's `supply_components` too, after that component, so that `add_to` can give a loop a coil and its setpoint
manager. A `FollowSystemNode` manager
follows the node its `reference_node` names: a plant or air loop (its supply outlet node) or a
component on a loop (its outlet node), which must be built before the loop the manager is on.

A `PipeIndoor` loses heat to the air around it, which has the temperature and the velocity of the schedules
`air_temp_sch_name` and `air_velocity_sch_name`. Its `construction_name` is a construction in the model. A loop whose
other pipes are adiabatic needs one in `demand_inlet_components` if the heat of its pump is not to build up while
nothing takes heat from it.

A setpoint manager can also stand in `oa_components`, where it goes on the outlet of the component
listed before it. This is how a heat exchanger gets the `OAPretreat` manager that controls it. The
manager takes its mixed air, outdoor air and return air nodes from the outdoor air system.

The effectiveness of a heat exchanger is given at 75% and 100% of its nominal air flow, and goes on along
the line through them at other air flows. EnergyPlus divides the air flow by the part load ratio of a
cycling fan, so a heat exchanger can see many times its nominal air flow. Where the effectiveness then falls
to zero, EnergyPlus stops it. `"eff_max_flow_frac": 1` keeps the effectiveness above the nominal air flow at
the one given for it. For other data, `sens_eff_heat_ff` and its like take a curve or table of the
effectiveness over that at 100% air flow, in place of the value at 75%.

A unitary system with a multispeed DX coil runs its fan at the full air flow when there is no load,
whatever its `no_load_cfm`, because EnergyPlus reads the ratio of a UnitarySystemPerformance:Multispeed
object. `"multispeed_performance": {}` gives the unit that object, with the ratios of the air flows the
unit and its stages state.

A `HeatPumpPlantLoopEIRHeating` or `...Cooling` takes its performance from `cap_ft`, `eir_ft` and `eir_fplr`,
the names a chiller has them by. `condenser_inlet_components` puts components in series ahead of its source
side, on its own branch of `condenser_loop_name`: a pump of its own in place of one for the loop. A `remove` or a
`replace` that takes the heat pump takes the pumps of its branch too.

A `GroundHeatExchangerVertical` is a borefield that other software has designed: the number and the length of
its boreholes, its pipes and grout, the ground, and its `g_functions` as pairs of ln(t/ts) and a value, with the
`g_function_reference_ratio` they are for. It leaves the fluid of its loop as it is, where OpenStudio by
itself makes that water.

A `CoilCoolingWaterToAirHeatPump` takes the data of a catalog as `total_cap_curve`, `sens_cap_curve` and
`power_curve`, and a `CoilHeatingWaterToAirHeatPump` as `cap_curve` and `power_curve`. EnergyPlus looks them up at
temperatures in K over 283.15 and at flows over the rated ones. `rated_eat_db_*`, `rated_eat_wb_*` and
`rated_ewt_*` are the temperatures the capacities and `rated_cop` are for.

To build a single component without a whole spec, for example in a measure, use
`build_component`. Names in the component spec resolve against the model:

```ruby
coil = OpenstudioStandards::HVAC.build_component(model, obj_type: 'CoilHeatingDXSingleSpeed',
                                                        name: 'Zone 1 HP Htg Coil', preset: 'default', rated_cop: 3.6)
```

## Air terminals

A zone on an air loop names its terminal in `air_terminal_info.air_terminal_type`. The fields a
type alone takes sit in a block of their own (`vav`, `reheat`, `piu`, `chilled_beam`,
`inlet_mixer`).

A **chilled beam** (`AirTerminalSingleDuctConstantVolumeChilledBeam`) is the cooled beam object
with its coil, which goes on the chilled water loop `chilled_beam.chilled_water_loop_name` names.
What the block leaves out is autosized. A beam has no maximum air flow; its air flow is
`chilled_beam.supply_air_flow_*`.

An **inlet-side mixer** (`AirTerminalSingleDuctInletSideMixer`) mixes the air loop's supply,
typically a dedicated outdoor air system's, with zone air ahead of one zone unit, which then draws
the mixed air. The unit is one of the zone's `zone_equipment`: a fan coil, packaged terminal air
conditioner or heat pump, water-to-air heat pump, VRF terminal, unit ventilator or unitary system.
When the zone has more than one such unit, `inlet_mixer.unit_name` says which. The mixer has no
availability schedule and no maximum air flow of its own, and a spec that gives it either is
refused.

```json
{ "zone_name": "Office", "air_loop_name": "DOAS",
  "air_terminal_info": { "air_terminal_type": "AirTerminalSingleDuctInletSideMixer", "name": "Office Mixer" },
  "zone_equipment": [ { "obj_type": "ZoneHVACFourPipeFanCoil", "name": "Office Fan Coil",
                        "hot_water_loop_name": "HW Loop", "chilled_water_loop_name": "CHW Loop", "no_ventilation": true } ] }
```

A **VAV terminal** takes its minimum air flow in one of three ways, each with its own key:
`vav.min_flow_frac` (a constant fraction), `vav.min_flowfrac_schedule` (a scheduled fraction), or
the terminal-level `min_airflow_*` (a fixed flow). Giving two of them is refused.
`vav.min_turndown_schedule` multiplies whichever applies. `vav.heat_flow_*`, the air flow during
reheat, is applied as a fraction of `max_airflow_*`, which must be given with it.
`reheat.max_hw_flow_*` and `reheat.min_hw_flow_*` limit the water flow of a hot water reheat coil.

A **fan-powered terminal** takes its flows in the `piu` block. The primary air comes from the air
loop and the secondary air is zone air the unit's fan draws in. `max_primary_airflow_*` is the
maximum primary flow (on a parallel unit the terminal's `max_airflow_*` is that flow too, so give
one of them). `max_secondary_airflow_*` is a parallel unit's fan flow; a series unit's fan moves
all of its air, which is `max_airflow_*`. The minimum primary flow is a fraction of the maximum:
`min_primary_airflow_frac`, or `min_primary_airflow_*` as a flow, which is divided by the maximum.

A **heat and cool VAV terminal** (`AirTerminalSingleDuctVAVHeatAndCoolNoReheat` and
`AirTerminalSingleDuctVAVHeatAndCoolReheat`) opens its damper from the minimum for heating as it does
for cooling, as on a variable speed heat pump rooftop unit. Of the `vav` block it takes
`min_flow_frac`, `min_turndown_schedule` and, with reheat, `max_reheat_air_temp_*`.

A terminal takes its zone off the air loops the zone is on. With `keep_air_loops: true` in the zone's
entry the zone stays on them too, as one does that has a dedicated outdoor air system beside its own
packaged unit.

## Low temperature radiant systems

A `ZoneHVACLowTempRadiantVarFlow` in a zone's `zone_equipment` declares more than its loop and
coils, because a radiant system works through the building:

- **The slab.** The zone's floors, or its ceilings for `radiant_type: "ceiling"`, take an
  internal-source construction with the tubes in its concrete, and a surface adjacent to one takes
  the same construction reversed. `slab` says how, for the surfaces on the ground (`ground`), those
  outdoors (`exposed`: roofs, and floors over outdoor air) and those between spaces (`interior`,
  adiabatic ones included):

  | Value | The surface |
  | --- | --- |
  | `new` (the default) | Gets a new construction: 5 in. of concrete, insulated outside when it is on the ground or outdoors |
  | `existing` | Keeps its construction, with the tubes in its concrete, so its thermal resistance stays. Refused when it has no concrete 2 in. thick |
  | `none` | Is left alone, and the system does not work through it |

  `tube_depth_*` is the concrete between the tubes and the zone's side (1.5 in.), and `tube_spacing_*`
  the distance between tubes (9 in.). `ground_insulation_*` and `exposed_insulation_*` are for new
  slabs, by climate zone when absent. `include_carpet` adds a carpet tile to the floor side of a new
  slab, `carpet_thickness_*` thick (1/4 in. when absent): on a radiant floor, or on the floor above a
  radiant ceiling.

  A slab carries one radiant system. A second one that needs the same slab from its other side is
  refused: give one of the two `interior: "none"`.
- **Availability.** `schedule_name` names a schedule, or a preset builds one:
  `radiant_availability_type` (`all_day`, `precool`, `afternoon_shutoff`, `occupancy`), or
  `radiant_lockout` with its start and end times, which takes the preset's place.
- **The slab setpoint.** `control_strategy` selects how it is controlled:

| `control_strategy` | Slab setpoint | Reads |
| --- | --- | --- |
| `proportional_control` | Follows the previous day's zone temperatures, by energy management system programs (Raftery et al. 2017). The zone thermostat is given 20 C heating and 26 C cooling schedules | `use_zone_occupancy_for_control`, `occupied_percentage_threshold`, `proportional_gain`; `model_occ_hr_start` and `model_occ_hr_end` when the zone's own occupancy is not used |
| `oa_based_control` | Follows the rolling mean outdoor temperature of the model's weather file | `slab_setpoint_reset` |
| `constant_control` | A constant 22 C | |
| `none`, or absent | The coils' control temperature schedules apply | |

Three things about the building decide what a slab loses:

- **An F-factor floor** is changed to a floor on the ground, because EnergyPlus stops at an internal
  source in one.
- **Ground temperatures.** Without a `Site:GroundTemperature:BuildingSurface`, EnergyPlus keeps the
  ground under the slab at 18 C all year. The creator logs that and does not set one.
- **Adiabatic surfaces.** EnergyPlus gives the back of an adiabatic surface the temperature of its
  front, so part of the heat from the tubes leaves the building there. In a room with a floor of that
  kind the loss was 30% of the heat for a bare new slab, and 75% with carpet over it. The typical
  buildings have such floors between stories. The creator logs it; matched surfaces do not have it.

Every strategy also reads `switch_over_time_hr` and controls a slab temperature, so
`temperature_control_type` must be `SurfaceFaceTemperature` (the default with a strategy) or
`SurfaceInteriorTemperature`. A strategy gives the heating and cooling coils one slab setpoint,
which EnergyPlus runs only when the system reaches zero flow at its setpoint, so
`setpoint_control_type` is `ZeroFlowPower` with a strategy (the default then; `HalfFlowPower` is
refused).

The strategies are the shared methods in `radiant_system_controls.rb`, which keep some settings in
one model-wide schedule or program: the switch-over time, the proportional gain, the stated
occupied hours and the outdoor air reset. Radiant systems in one spec must agree on them; a second
system that states a different value is refused instead of being quietly given the first one's.
A strategy the model cannot support is refused too: `oa_based_control` without a weather file,
or zone occupancy control in a zone with no people.

## The examples

| Example | What it shows |
| --- | --- |
| `psz_ac.json` | The simplest complete air system: one packaged unit per zone. Start here. |
| `vav_chw_hw.json` | Multi-zone VAV over chilled and hot water plants, two chillers, a condenser loop, and a waterside economizer as a deferred pass. |
| `doas_fpfc.json` | A zone served by an air loop *and* its own zone equipment at once. |
| `vrf_doas.json` | Condensing units built before the terminals that name them. |
| `wshp_ground_loop.json` | A ground heat exchanger driven by an EMS program, and a shared schedule two objects must follow. |
| `retrofit/hydronic_gshp.json` | A [retrofit](#retrofits): boilers and chillers replaced with heat pumps on a ground loop, in any model that has them. |

## Building a typical model from a spec

`CreateTypical.create_typical_building_from_model(model, template, hvac_spec: spec)` builds the
spec in place of a system type (`hvac_system_type`) or a user mapping (`user_hvac_mapping`, which
cannot be given with it), at the point in the build where those would add HVAC: after the
geometry, loads and thermostats, so zone group selectors select the zones the geometry tagged.
It is built [strictly](#strict-builds) unless `hvac_strict: false` is given.

Two things then follow from the spec rather than from the template:

- **Standard sizing and controls.** The top-level `apply_standard_sizing_and_controls` says whether
  the steps that follow a system type follow the spec's systems too: PRM sizing parameters, a sizing
  run, the VAV terminal and multizone outdoor air adjustments, the prototype HVAC assumptions, the
  efficiency standard, and the typical night cycle tolerance.

  | Value | What a stated value becomes | What a value left out becomes |
  | --- | --- | --- |
  | `false` (the default) | stays | the creator's default |
  | `"fill"` | stays | the template's |
  | `true` | the template's | the template's |

  Use `"fill"` for a building known in part, such as an existing one. See
  [Values the spec states, and the standard](#values-the-spec-states-and-the-standard).
- **What always follows HVAC.** The NIST infiltration schedules and exhaust fans following their
  air loop's availability are applied either way.

A conditioned zone (one with a thermostat) that no system serves afterwards is logged as a
warning naming it. A spec that cannot be built logs the error and the build returns false.
`HVAC::ZoneGroups.selectors(spec)` lists every zone group selector of a spec without a model, so a
caller that knows the zone groups a building will have can check them first.

## Starting from a typical system

`compose_hvac_spec` gives the spec of a system type, so that a system need not be written from
nothing: ask for the nearest typical one, change what is known, and build it.

```ruby
hvac = OpenstudioStandards::HVAC
spec = hvac.compose_hvac_spec(model, 'VAV chiller with gas boiler reheat', template: '90.1-2013')

boiler = spec[:plant_loop_info].flat_map { |loop| loop[:supply_branches].flatten }.find { |part| part[:obj_type] == 'BoilerHotWater' }
boiler[:eff] = 0.71

hvac.apply_hvac(model, spec, strict: true)
```

The system types are those of `create_cbecs_hvac_system`. The model needs its zones and thermostats,
since a system type is fitted to them, and is not changed. The result is plain data with symbol
keys, and builds the same from JSON.

- **Zones.** Without `zones:` the spec is for the whole building, divided by occupancy type and by
  story as `create_typical_building_from_model` divides it. Where the zones of a
  [zone group](#zone-groups), or its zones on one story, all get the same system, they have one
  entry. The zones of a group that differ are named, as are all zones with `zone_groups: false`.
- **It builds the same system.** The spec is collected from the system type's own methods as they
  build in a copy of the model. It is then built strictly in another copy, and the two models are
  compared: every object and field, and the equipment and zones of each loop. Names can differ,
  since an entry for a zone group puts the zone's name last. A system a spec cannot hold raises an
  error that says what would be lost.
- **Condenser loops.** `design_info.size_for_design_wet_bulb: true` takes the approach temperature
  from the design wet bulb of the model's weather, as 90.1 does, and the loop temperatures, the
  setpoint manager and a variable speed tower's design temperatures from that. To state any of these,
  remove the key: a loop that has it cannot also state them.

### Typical values are not stated values

A composed spec is full of values nobody has checked on a building. Its `starting_point` says which
typical system they came from:

```json
{
  "custom_system_type": "VAV chiller with gas boiler reheat",
  "apply_standard_sizing_and_controls": "fill",
  "starting_point": { "hvac_system_type": "VAV chiller with gas boiler reheat", "template": "90.1-2013" }
}
```

`apply_hvac` composes that system again and records as
[stated](#values-the-spec-states-and-the-standard) only what differs from it. A standard applied
afterwards replaces the typical values, as it does for a system type, and keeps the ones changed. In
the example above the boiler keeps its efficiency of 0.71 and the chiller gets the template's COP.

- A value set to what the typical system has already is not recorded. To have a standard keep it,
  remove `starting_point`, and every value in the spec counts as stated.
- An object is matched by its name. All the values of a renamed or added one are stated.
- Composing the system again takes a few seconds, more on a building with many zones.
- Build the spec in the model it was composed for, or one with the same zones and zone groups.

### Other systems

`capture_hvac_spec` does the same for anything the `model_add_*` methods build:

```ruby
spec = hvac.capture_hvac_spec(model) do |copy|
  hot_water = hvac.model_add_hw_loop(copy, 'NaturalGas')
  hvac.model_add_baseboard(copy, copy.getThermalZones, hot_water_loop: hot_water)
end
```

The block gets a copy of the model and has to take its zones from it. The spec has no
`starting_point`, so its values are stated. What the block changes without a spec, such as a value
set on an object directly, is refused. So is `model_add_low_temp_radiant` on a hot water loop with a
central air source heat pump: the heat pump's program keeps the water temperature the loop had before
the method lowered it, which a loop built at the lower one does not.

## Values the spec states, and the standard

A standard's methods set efficiencies, curves and controls on whatever equipment is in the model.
So that they fill in what a spec leaves out and do not replace what it states, `apply_hvac` records
the stated values on each object, in its `hvac_stated_values` additional property, and every
standard from `Standard.build` puts them back after a method that changes the object. The record is
saved with the model, so a later measure that applies a template, such as ComStock's
`set_hvac_template`, keeps them too without a change to the measure.

```ruby
OpenstudioStandards::HVAC::StatedValues.of(boiler)    # => { "setNominalThermalEfficiency" => [0.77], "setName" => ["B-1"] }
OpenstudioStandards::HVAC::StatedValues.all(model)    # every object with stated values
OpenstudioStandards::HVAC::StatedValues.forget(boiler) # a standard applied later replaces them
```

What counts as stated is what the spec gives a value for. A builder's default and the values of a
packaged `preset` do not: a standard replaces those. A named `curve_type` does. A stated name stays
too, where a standard would add the size and efficiency to it.

Some values are settled together:

- **Fan efficiency.** A fan's total efficiency includes its motor's. With only `motor_eff` stated,
  the total becomes the standard's impeller efficiency times the stated motor efficiency.
- **Heat recovery effectiveness.** Any effectiveness stated keeps all of that heat exchanger's.
- **Demand control ventilation.** `dcv` stated as true or false is final. Left out, the standard adds
  it where the template requires it.
- **Supply air temperature.** A standard's reset takes the place of the setpoint manager at the supply
  outlet, so an air system whose spec gives one there gets no reset.
- **Equipment.** An air system built from a spec has the equipment the spec lists: a standard that
  requires an energy recovery ventilator does not add one.

A standard can still add controls the spec does not mention, such as a night cycle or optimum start.

Changing a value directly on the object does not change its record. A measure that replaces a stated
value and then applies a standard to that object has to call `forget` on it first, or the spec's
value comes back.

Nothing is recorded for a spec whose `apply_standard_sizing_and_controls` is true, with
`apply_hvac(..., keep_stated: false)`, or for the systems the `model_add_*` methods build, whose
values are the starting point a standard replaces. A spec
[composed from a typical system](#starting-from-a-typical-system) records only the values changed.

## Relationship to the system creators

The `model_add_*` methods in `create_hvac_system.rb` are thin translations of their keyword
arguments into a spec, which they hand to `apply_hvac`. Their public signatures and return values
are unchanged, so calling code is unaffected; the factory is simply the single object-creation path
underneath. They build the same model the earlier methods did, with three deliberate differences. Each is a
case where the earlier method asked OpenStudio for something it refused, and so built something
other than what was asked:

| Method | Earlier behavior | Now |
| --- | --- | --- |
| `model_add_cw_loop` with a "Fluid Bypass" single-speed tower | Sent the capacity control to the cell control field; the tower was built Fan Cycling | Sets the tower's capacity control to Fluid Bypass |
| `model_add_high_temp_radiant` with `heating_type: 'Electric'` | `'Electric'` is not an OpenStudio fuel; the heater stayed on natural gas | Builds the heater on electricity |
| `model_add_split_ac` with a cycling fan (the default) | Added a `FanOnOff` to the air loop, which only accepts it inside a unitary system; the system had no supply fan | Wraps the fan and coils in a unitary system controlled from the first zone |

`model_add_vav_reheat`, `model_add_cav`, `model_add_vav_pfp_boxes`, `model_add_pvav_pfp_boxes` and
`model_add_unitheater` took a `fan_pressure_rise` and ignored it, since the packaged fan preset's
applied. A pressure rise the caller gives is now the fan's. The default is nil, for the preset's, so
a call that gives none builds the same fan as before.

`model_add_unitheater` is otherwise unchanged: its default `fan_control_type: 'ConstantVolume'` is not an
OpenStudio fan control type and always built `OnOff`, which the composer now sets explicitly.

`model_add_low_temp_radiant` builds the same slabs, loops, availability and controls as before, except:

- A zone without people, under proportional control, follows the stated occupied hours. Its slab
  setpoint used to stay at 20 C all year.
- A floor with an F-factor construction is changed to one on the ground. EnergyPlus used to stop.
- A slab two radiant systems would share is refused, and so are `HalfFlowPower` with a control
  strategy and outdoor air control without a weather file.
- The zone demand controls of the plant compare the zone with the thermostat it has. They used to read
  the schedules the slab control had just replaced.
- Only the nodes at the radiant coils are renamed. It used to rename every node of both plant loops.

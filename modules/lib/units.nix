{ config, lib, ... }:
{
  customLib.units =
    let
      inherit (config.customLib.math) mod;
      inherit (lib.lists) findFirstIndex;
      inherit (lib.strings) stringToCharacters;
      inherit (builtins)
        concatStringsSep
        substring
        stringLength
        elemAt
        filter
        foldl'
        isInt
        match
        div
        seq
        toJSON
        ;

      kindBases = {
        rate = "KiB/s";
        duration = "seconds";
      };

      # Scale is relative to the kind's base unit.
      units = {
        "KiB/s" = {
          kind = "rate";
          scale = 1;
        };
        "MiB/s" = {
          kind = "rate";
          scale = 1024;
        };
        "GiB/s" = {
          kind = "rate";
          scale = 1048576;
        };
        seconds = {
          kind = "duration";
          scale = 1;
        };
        minutes = {
          kind = "duration";
          scale = 60;
        };
        hours = {
          kind = "duration";
          scale = 3600;
        };
      };

      # parse cannot read back anything wider, so render refuses it too.
      maxDigits = 18;

      knownKinds = "known: ${concatStringsSep ", " (builtins.attrNames kindBases)}";

      assertKind =
        kind: if kindBases ? ${kind} then kind else throw "unknown kind '${kind}' (${knownKinds})";

      row =
        kind: unit:
        if !(units ? ${unit}) then
          throw "unknown unit '${unit}' (known: ${concatStringsSep ", " (builtins.attrNames units)})"
        else if kind != null && units.${unit}.kind != kind then
          throw "'${unit}' is a ${units.${unit}.kind} unit, not ${kind} (known: ${
            concatStringsSep ", " (filter (u: units.${u}.kind == kind) (builtins.attrNames units))
          })"
        else
          units.${unit};

      digitOf =
        c:
        let
          i = findFirstIndex (d: d == c) null (stringToCharacters "0123456789");
        in
        if i == null then throw "'${c}' is not a decimal digit" else i;

      assertInt = value: if isInt value then value else throw "value ${toJSON value} is not an integer";

      assertWidth =
        shown: digits:
        if stringLength digits > maxDigits then
          throw "${shown} is wider than the ${toString maxDigits} digits supported"
        else
          shown;
    in
    # The option merge rewrites every lambda as `arg: merge (f arg)`, keeping
    # currying, so the functor keeps its two arguments.
    rec {
      __functor =
        _self: kind: def:
        convert kind def;

      # A { value; unit; } in the base unit of `kind`.
      convert =
        kind: def:
        let
          entry = row (assertKind kind) def.unit;
          checked = assertInt def.value;
          # Integer division so the bound is exact; `/` would round through a float.
          limit = div 9223372036854775807 entry.scale;
        in
        if checked > limit || checked < -limit then
          throw "${toString checked} ${def.unit} is too large to convert"
        else
          checked * entry.scale;

      qty =
        unit: value:
        let
          checked = assertInt value;
        in
        {
          inherit unit;
          value = checked;
          inherit (row null unit) kind;
        };

      # parse "4 minutes" == { kind = "duration"; unit = "minutes"; value = 4; }
      parse =
        str:
        let
          pair = match "^[[:space:]]*([^[:space:]]+)[[:space:]]+([^[:space:]]+)[[:space:]]*$" str;
          number = if pair == null then null else elemAt pair 0;
          negative = number != null && substring 0 1 number == "-";
          body =
            if negative then
              substring 1 (stringLength number - 1) number
            else if pair == null then
              ""
            else
              number;
        in
        if pair == null then
          throw "expected \"<number> <unit>\", got ${toJSON str}"
        else if match "^-?[0-9]+$" number == null then
          throw "'${number}' is not an integer number"
        else
          let
            unit = elemAt pair 1;
            magnitude = foldl' (acc: c: acc * 10 + digitOf c) 0 (stringToCharacters body);
          in
          seq (assertWidth number body) {
            inherit unit;
            value = if negative then -magnitude else magnitude;
            inherit (row null unit) kind;
          };

      # Rejects what parse could not read back, keeping the two inverse.
      render =
        {
          kind ? null,
          value,
          unit,
        }:
        let
          checked = assertInt value;
          text = toString checked;
          negative = substring 0 1 text == "-";
          digits = if negative then substring 1 (stringLength text - 1) text else text;
        in
        seq (row kind unit) "${assertWidth text digits} ${unit}";

      # Whole numbers only: 90 minutes is not 1 (or 1.5) hours.
      inUnit =
        {
          value,
          unit,
          ...
        }:
        to:
        let
          from = row null unit;
          into = row from.kind to;
          scaled = assertInt value * from.scale;
          whole = div scaled into.scale;
        in
        if scaled - whole * into.scale != 0 then
          throw "${toString value} ${unit} is not a whole number of ${to}"
        else
          whole;

      base = kind: kindBases.${assertKind kind};

      # Unit names of a kind.
      known =
        kind:
        let
          checked = assertKind kind;
        in
        filter (u: units.${u}.kind == checked) (builtins.attrNames units);

      mibToBytes = mib: mib * 1024 * 1024;
      rateToKiBps = convert "rate";
      durationToSeconds = convert "duration";

      # Bits of a non-negative integer, MSB first.
      toBinary =
        n:
        let
          go =
            acc: remaining: if remaining == 0 then acc else go ([ (mod remaining 2) ] ++ acc) (remaining / 2);
        in
        if n == 0 then [ 0 ] else go [ ] n;
    };
}

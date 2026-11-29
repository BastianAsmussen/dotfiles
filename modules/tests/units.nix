{ config, ... }:
{
  perSystem =
    { pkgs, lib, ... }:
    let
      units = config.flake.lib.custom.units;

      inherit (units)
        mibToBytes
        toBinary
        ;

      caught = expr: (builtins.tryEval (builtins.deepSeq expr null)).success;

      kinds = [
        "rate"
        "duration"
      ];
      allUnits = lib.concatMap units.known kinds;

      mibCases = [
        {
          name = "testMibToBytesConversion";
          expr = mibToBytes 256;
          expected = 268435456;
        }
        {
          name = "testZeroMib";
          expr = mibToBytes 0;
          expected = 0;
        }
        {
          name = "testNegativeMib";
          expr = mibToBytes (-1024);
          expected = -1073741824;
        }
      ];

      functorCases = [
        {
          name = "testFunctorPartialIsLambda";
          expr = builtins.typeOf (units "rate");
          expected = "lambda";
        }
        {
          name = "testFunctorRateCall";
          expr = units "rate" {
            value = 4;
            unit = "MiB/s";
          };
          expected = 4096;
        }
        {
          name = "testFunctorDurationCall";
          expr = units "duration" {
            value = 4;
            unit = "minutes";
          };
          expected = 240;
        }
        {
          name = "testFunctorSelfApplied";
          expr = units.__functor units "duration" {
            value = 2;
            unit = "hours";
          };
          expected = 7200;
        }
        {
          name = "testFunctorWrongKindFails";
          expr = caught (
            units "rate" {
              value = 1;
              unit = "minutes";
            }
          );
          expected = false;
        }
      ];

      registryCases = [
        {
          name = "testRoundTripAllUnits";
          expr = builtins.all (u: units.parse (units.render (units.qty u 7)) == units.qty u 7) allUnits;
          expected = true;
        }
        {
          name = "testRoundTripNegative";
          expr = units.parse (units.render (units.qty "minutes" (-90))) == units.qty "minutes" (-90);
          expected = true;
        }
        {
          name = "testRenderQty";
          expr = units.render (units.qty "MiB/s" 4);
          expected = "4 MiB/s";
        }
        {
          name = "testRoundTripZero";
          expr = units.parse (units.render (units.qty "hours" 0)) == units.qty "hours" 0;
          expected = true;
        }
        {
          name = "testInUnitSameUnitIdentity";
          expr = builtins.all (
            k: builtins.all (u: units.inUnit (units.qty u 5) u == 5) (units.known k)
          ) kinds;
          expected = true;
        }
        {
          name = "testInUnitRateToBase";
          expr = units.inUnit (units.qty "GiB/s" 2) "KiB/s";
          expected = 2097152;
        }
        {
          name = "testInUnitDurationToHours";
          expr = units.inUnit (units.qty "minutes" 120) "hours";
          expected = 2;
        }
        {
          name = "testInUnitDownConvert";
          expr = units.inUnit (units.qty "KiB/s" 1024) "MiB/s";
          expected = 1;
        }
        {
          name = "testInUnitZero";
          expr = units.inUnit (units.qty "KiB/s" 0) "MiB/s";
          expected = 0;
        }
        {
          name = "testInUnitNegativeExact";
          expr = units.inUnit (units.qty "minutes" (-120)) "hours";
          expected = -2;
        }
        {
          name = "testConvertBaseIsIdentity";
          expr = map (
            k:
            units.convert k {
              value = 7;
              unit = units.base k;
            }
          ) kinds;
          expected = [
            7
            7
          ];
        }
        {
          name = "testBaseInKnown";
          expr = builtins.all (k: builtins.elem (units.base k) (units.known k)) kinds;
          expected = true;
        }
        {
          name = "testKnownRateUnits";
          expr = units.known "rate";
          expected = [
            "GiB/s"
            "KiB/s"
            "MiB/s"
          ];
        }
        {
          name = "testAliasesEqualConvert";
          expr = [
            (
              units.rateToKiBps {
                value = 4;
                unit = "MiB/s";
              } == units.convert "rate" {
                value = 4;
                unit = "MiB/s";
              }
            )
            (
              units.durationToSeconds {
                value = 4;
                unit = "hours";
              } == units.convert "duration" {
                value = 4;
                unit = "hours";
              }
            )
            (units.rateToKiBps {
              value = 4;
              unit = "MiB/s";
            })
          ];
          expected = [
            true
            true
            4096
          ];
        }
      ];

      parseCases = [
        {
          name = "testParseDuration";
          expr = units.parse "4   minutes ";
          expected = {
            kind = "duration";
            unit = "minutes";
            value = 4;
          };
        }
        {
          name = "testParseRate";
          expr = units.parse "4 MiB/s";
          expected = {
            kind = "rate";
            unit = "MiB/s";
            value = 4;
          };
        }
        {
          name = "testParseLeadingZeros";
          expr = (units.parse "007 seconds").value;
          expected = 7;
        }
        {
          name = "testParseNegativeLeadingZeros";
          expr = (units.parse "-007 minutes").value;
          expected = -7;
        }
        {
          name = "testParseNegativeZero";
          expr = (units.parse "-0 seconds").value;
          expected = 0;
        }
        {
          name = "testParseNegative";
          expr = (units.parse "-12 minutes").value;
          expected = -12;
        }
        {
          name = "testParse18DigitsIsExact";
          expr = (units.parse "999999999999999999 seconds").value;
          expected = 999999999999999999;
        }
        {
          name = "testParse19DigitsFails";
          expr = caught (units.parse "1000000000000000000 seconds");
          expected = false;
        }
        {
          name = "testParseHugeFails";
          expr = caught (units.parse "99999999999999999999 seconds");
          expected = false;
        }
        {
          name = "testParseFloatFails";
          expr = caught (units.parse "1.5 MiB/s");
          expected = false;
        }
        {
          name = "testParseEmptyFails";
          expr = caught (units.parse "");
          expected = false;
        }
        {
          name = "testParseWhitespaceOnlyFails";
          expr = caught (units.parse "   ");
          expected = false;
        }
        {
          name = "testParseMissingUnitFails";
          expr = caught (units.parse "4");
          expected = false;
        }
        {
          name = "testParseExtraTokensFails";
          expr = caught (units.parse "4 MiB/s extra");
          expected = false;
        }
        {
          name = "testParseHexFails";
          expr = caught (units.parse "0x10 seconds");
          expected = false;
        }
        {
          name = "testParsePlusSignFails";
          expr = caught (units.parse "+4 MiB/s");
          expected = false;
        }
        {
          name = "testParseTabSeparator";
          expr = units.parse "4\tminutes";
          expected = {
            kind = "duration";
            unit = "minutes";
            value = 4;
          };
        }
        {
          name = "testParseTrailingNewline";
          expr = (units.parse "4 minutes\n").value;
          expected = 4;
        }
        {
          name = "testParseUnknownUnitFails";
          expr = caught (units.parse "1 MB/s");
          expected = false;
        }
      ];

      validationCases = [
        {
          name = "testQtyUnknownUnitFails";
          expr = caught (units.qty "MB/s" 1);
          expected = false;
        }
        {
          name = "testQtyFloatFails";
          expr = caught (units.qty "hours" 1.5);
          expected = false;
        }
        {
          name = "testConvertWrongKindFails";
          expr = caught (
            units.convert "rate" {
              value = 1;
              unit = "minutes";
            }
          );
          expected = false;
        }
        {
          name = "testRateAliasWrongKindFails";
          expr = caught (
            units.rateToKiBps {
              value = 1;
              unit = "minutes";
            }
          );
          expected = false;
        }
        {
          name = "testDurationAliasUnknownUnitFails";
          expr = caught (
            units.durationToSeconds {
              value = 1;
              unit = "days";
            }
          );
          expected = false;
        }
        {
          name = "testInUnitForgedKindFails";
          expr = caught (
            units.inUnit {
              kind = "duration";
              unit = "GiB/s";
              value = 1;
            } "seconds"
          );
          expected = false;
        }
        {
          name = "testInUnitCrossKindTargetFails";
          expr = caught (units.inUnit (units.qty "MiB/s" 4) "hours");
          expected = false;
        }
        {
          name = "testInUnitInexactFails";
          expr = caught (units.inUnit (units.qty "minutes" 90) "hours");
          expected = false;
        }
        {
          name = "testInUnitNegativeInexactFails";
          expr = caught (units.inUnit (units.qty "minutes" (-90)) "hours");
          expected = false;
        }
        {
          name = "testInUnitFloatFails";
          expr = caught (
            units.inUnit {
              unit = "minutes";
              value = 1.5;
            } "hours"
          );
          expected = false;
        }
        {
          name = "testInUnitUnknownTargetFails";
          expr = caught (units.inUnit (units.qty "KiB/s" 1) "MB/s");
          expected = false;
        }
        {
          name = "testRenderUnknownUnitFails";
          expr = caught (
            units.render {
              value = 1;
              unit = "furlongs";
            }
          );
          expected = false;
        }
        {
          name = "testRenderKindMismatchFails";
          expr = caught (
            units.render {
              kind = "duration";
              unit = "MiB/s";
              value = 1;
            }
          );
          expected = false;
        }
        {
          name = "testConvertWideValue";
          expr = units.convert "duration" {
            value = 4611686018427387904;
            unit = "seconds";
          };
          expected = 4611686018427387904;
        }
        {
          name = "testConvertScalingOverflowFails";
          expr = caught (
            units.convert "rate" {
              value = 1000000000000000000;
              unit = "MiB/s";
            }
          );
          expected = false;
        }
        {
          name = "testQtyAcceptsWideValue";
          expr = (units.qty "seconds" 4611686018427387904).value;
          expected = 4611686018427387904;
        }
        {
          name = "testRenderWideValueFails";
          expr = caught (
            units.render {
              unit = "seconds";
              value = 4611686018427387904;
            }
          );
          expected = false;
        }
        {
          name = "testBaseUnknownKindFails";
          expr = caught (units.base "bogus");
          expected = false;
        }
        {
          name = "testKnownUnknownKindFails";
          expr = caught (units.known "bogus");
          expected = false;
        }
      ];

      toBinaryCases = [
        {
          name = "testToBinaryZero";
          expr = toBinary 0;
          expected = [ 0 ];
        }
        {
          name = "testToBinaryOne";
          expr = toBinary 1;
          expected = [ 1 ];
        }
        {
          name = "testToBinaryTwo";
          expr = toBinary 2;
          expected = [
            1
            0
          ];
        }
        {
          name = "testToBinaryThree";
          expr = toBinary 3;
          expected = [
            1
            1
          ];
        }
        {
          name = "testToBinaryEight";
          expr = toBinary 8;
          expected = [
            1
            0
            0
            0
          ];
        }
        {
          name = "testToBinaryFifteen";
          expr = toBinary 15;
          expected = [
            1
            1
            1
            1
          ];
        }
        {
          name = "testToBinary42";
          expr = toBinary 42;
          expected = [
            1
            0
            1
            0
            1
            0
          ];
        }
      ];

      pow2Inputs = [
        1
        2
        4
        8
        16
        32
        64
      ];
      pow2Cases = map (
        i:
        let
          idx = lib.lists.findFirstIndex (x: x == i) null pow2Inputs;
          zerosCount = if idx == null then 0 else idx;
          zeros = builtins.genList (_: 0) zerosCount;
          expected = [ 1 ] ++ zeros;
        in
        {
          inherit expected;

          name = "testToBinaryPowersOf2${toString i}";
          expr = toBinary i;
        }
      ) pow2Inputs;

      cases = builtins.listToAttrs (
        map
          (c: {
            inherit (c) name;
            value = {
              inherit (c) expr expected;
            };
          })
          (
            mibCases
            ++ functorCases
            ++ registryCases
            ++ parseCases
            ++ validationCases
            ++ toBinaryCases
            ++ pow2Cases
          )
      );
      results = lib.runTests cases;
    in
    {
      checks.tests-units =
        if results == [ ] then
          pkgs.runCommandLocal "tests-units-pass" { } "touch $out"
        else
          pkgs.runCommandLocal "tests-units-fail"
            {
              RESULTS = lib.concatStringsSep "\n" (
                map (r: ''
                  ${r.name}:
                    expected: ${lib.generators.toPretty { } r.expected}
                    got:      ${lib.generators.toPretty { } r.result}
                '') results
              );
            }
            ''
              printf "Failed Tests:\n\n%s\n" "$RESULTS" >&2
              exit 1
            '';
    };
}

{ lib }:
let
  durationSeconds =
    value:
    if builtins.isInt value then
      value
    else if builtins.isString value then
      let
        m = builtins.match "^([0-9]+)(s|sec|m|min)?$" value;
      in
      if m == null then
        null
      else
        let
          n = lib.toIntBase10 (builtins.elemAt m 0);
          u = builtins.elemAt m 1;
        in
        if u == "m" || u == "min" then n * 60 else n
    else
      null;

  hasReachableStartLimit =
    {
      restart ? null,
      interval ? null,
      burst ? null,
      restartSec ? null,
    }:
    let
      intervalSec = durationSeconds interval;
      delaySec = durationSeconds restartSec;
    in
    restart == "on-failure"
    && intervalSec != null
    && builtins.isInt burst
    && delaySec != null
    && burst > 0
    && delaySec > 0
    && intervalSec > burst * delaySec;
in
{
  inherit
    durationSeconds
    hasReachableStartLimit
    ;
}

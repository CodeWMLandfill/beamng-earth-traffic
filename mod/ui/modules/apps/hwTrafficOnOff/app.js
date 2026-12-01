// "Traffic: On/Off" UI app: the mod's master switch (hwTraffic_main.setEnabled). Off hands every car back to the
// game's traffic and stops all of the mod's work; the choice is saved, so the mod stays off after a restart.
angular.module('beamng.apps')
.directive('hwTrafficOnOff', [function () {
  return {
    template:
      '<div style="width:100%;height:100%;display:flex;">' +
      '  <button ng-click="toggle()" ng-disabled="state === null" ' +
      '          style="flex:1;font-size:14px;cursor:pointer;">' +
      '    {{ state === null ? "Traffic mod not loaded" : (state ? "Traffic mod: ON" : "Traffic mod: OFF") }}' +
      '  </button>' +
      '</div>',
    replace: true,
    restrict: 'EA',
    link: function (scope) {
      scope.state = null;
      var ask = 'extensions.hwTraffic_main and extensions.hwTraffic_main.isEnabled()';
      function refresh() {
        bngApi.engineLua(ask, function (v) {
          scope.$evalAsync(function () { scope.state = (v === true || v === false) ? v : null; });
        });
      }
      scope.toggle = function () {
        bngApi.engineLua('extensions.hwTraffic_main and extensions.hwTraffic_main.toggleEnabled()', function () { refresh(); });
      };
      refresh();
      var timer = setInterval(refresh, 2000);
      scope.$on('$destroy', function () { clearInterval(timer); });
    }
  };
}]);

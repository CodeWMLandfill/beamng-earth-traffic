// "Report a bug" UI app. The button asks the GE Lua extension to collect the
// mod version, map, vehicle and last log lines, then open a prefilled GitHub
// issue form in the browser. No token is needed: the player submits it.
angular.module('beamng.apps')
.directive('hwTrafficReportBug', [function () {
  return {
    template:
      '<div style="width:100%;height:100%;display:flex;">' +
      '  <button ng-click="report()" ng-disabled="busy" ' +
      '          style="flex:1;font-size:14px;cursor:pointer;">' +
      '    {{ busy ? "Opening browser…" : "Report a bug" }}' +
      '  </button>' +
      '</div>',
    replace: true,
    restrict: 'EA',
    link: function (scope) {
      scope.busy = false;
      bngApi.engineLua('extensions.load("hwTraffic_feedback")');
      scope.report = function () {
        scope.busy = true;
        bngApi.engineLua('extensions.hwTraffic_feedback.reportBug()');
        setTimeout(function () { scope.$evalAsync(function () { scope.busy = false; }); }, 3000);
      };
    }
  };
}]);

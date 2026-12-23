<#
  xampp-doctor.ps1 - Diagnóstico y reparación de XAMPP en Windows.

  -Modo diagnostico : solo mira (y prueba a arrancar Apache/MySQL si están parados).
  -Modo reparar     : mira, arregla lo que tenga arreglo (con copias) y vuelve a comprobar.
  -Xampp <carpeta>  : si XAMPP no está en <unidad>:\xampp.
  -SinArranque      : no prueba a arrancar Apache ni MySQL.
  -Modo deshacer    : devuelve los archivos de configuración a como estaban antes de una reparación
                      (la última, o la de -Copia <aaaammdd-hhmmss>), usando _copias_reparacion.

  Compatible con Windows PowerShell 5.1 (el que trae Windows 10/11).
#>
param(
  [ValidateSet('diagnostico', 'reparar', 'deshacer')][string]$Modo = 'diagnostico',
  [string]$Xampp = '',
  [string]$Copia = '',
  [switch]$SinArranque
)

$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
$Reparar = ($Modo -eq 'reparar')
$TS = Get-Date -Format 'yyyyMMdd-HHmmss'
$Aqui = Split-Path -Parent $MyInvocation.MyCommand.Path
$Base = Split-Path -Parent $Aqui
$DirInformes = Join-Path $Base 'informes'
New-Item -ItemType Directory -Force -Path $DirInformes | Out-Null
$Informe = Join-Path $DirInformes ('{0}-{1}-{2}.txt' -f $Modo, $env:COMPUTERNAME, $TS)
$Latin1 = [Text.Encoding]::GetEncoding(28591)   # lee y escribe los bytes tal cual
$Hallazgos = New-Object System.Collections.ArrayList
$EsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
  [Security.Principal.WindowsBuiltInRole]::Administrator)
try { $Host.UI.RawUI.WindowTitle = "XAMPP - $Modo" } catch { }

# =====================================================================
#  Utilidades
# =====================================================================

function Escribir([string]$Texto = '', [string]$Color = '') {
  if ($Color) { Write-Host $Texto -ForegroundColor $Color } else { Write-Host $Texto }
  Add-Content -LiteralPath $Informe -Value $Texto -Encoding UTF8
}

# Solo al informe (datos en bruto que en pantalla molestan)
function Detalle([string]$Texto = '') { Add-Content -LiteralPath $Informe -Value $Texto -Encoding UTF8 }

function Seccion([string]$Texto) {
  Escribir ''
  Escribir ('=' * 72) 'DarkGray'
  Escribir "  $Texto" 'Cyan'
  Escribir ('=' * 72) 'DarkGray'
}

function Hallazgo {
  param(
    [string]$Id,
    [ValidateSet('ERROR', 'AVISO', 'OK', 'INFO')][string]$Nivel,
    [string]$Titulo,
    [string]$Explicacion = '',
    [scriptblock]$Arreglo = $null,
    [hashtable]$Datos = @{},
    [string]$QueHace = '',
    [switch]$Arriesgado
  )
  if (@($script:Hallazgos | Where-Object { $_.Id -eq $Id }).Count) { return }
  [void]$script:Hallazgos.Add([pscustomobject]@{
      Id = $Id; Nivel = $Nivel; Titulo = $Titulo; Explicacion = $Explicacion
      Arreglo = $Arreglo; Datos = $Datos; QueHace = $QueHace; Arriesgado = [bool]$Arriesgado
    })
  $col = @{ ERROR = 'Red'; AVISO = 'Yellow'; OK = 'Green'; INFO = 'Gray' }[$Nivel]
  Escribir ('[{0}] {1}' -f $Nivel, $Titulo) $col
  if ($Explicacion) { foreach ($l in ($Explicacion -split "`r?`n")) { Escribir "        $l" } }
  if ($Arreglo) {
    $extra = ''
    if ($Arriesgado) { $extra = ' (preguntará antes)' }
    Escribir ('        -> Arreglo: {0}{1}' -f $QueHace, $extra) 'DarkCyan'
  }
}

# En modo reparar no se para: lo que no borra nada de los alumnos se hace solo.
# Solo preguntan las que llevan -Preguntar (instalar software, crear data vacía, deshacer).
function Confirmar([string]$Pregunta, [switch]$Preguntar) {
  if ($Reparar -and -not $Preguntar) { Escribir "        $Pregunta -> sí (automático)"; return $true }
  $r = Read-Host "        $Pregunta (S/N)"
  return ($r -match '^\s*[sSyY]')
}

function Leer([string]$Ruta) {
  if ($Ruta -and (Test-Path -LiteralPath $Ruta -PathType Leaf)) { return [IO.File]::ReadAllText($Ruta, $Latin1) }
  return $null
}

function Respaldar([string]$Ruta) {
  if (-not (Test-Path -LiteralPath $Ruta -PathType Leaf)) { return }
  if ($Ruta.StartsWith("$X\", [StringComparison]::OrdinalIgnoreCase)) { $rel = $Ruta.Substring($X.Length + 1) }
  else { $rel = $Ruta -replace ':', '' }
  $dest = Join-Path $DirCopias $rel
  if (Test-Path -LiteralPath $dest) { return }
  New-Item -ItemType Directory -Force -Path (Split-Path -Parent $dest) | Out-Null
  Copy-Item -LiteralPath $Ruta -Destination $dest -Force
}

function Guardar([string]$Ruta, [string]$Texto) {
  Respaldar $Ruta
  $f = Get-Item -LiteralPath $Ruta -ErrorAction SilentlyContinue
  if ($f -and $f.IsReadOnly) { $f.IsReadOnly = $false }
  [IO.File]::WriteAllText($Ruta, $Texto, $Latin1)
  Escribir "        modificado: $Ruta (copia en $DirCopias)"
}

# Ejecuta un programa y devuelve @{ Codigo; Salida } sin colgarse nunca
function Ejecutar([string]$Exe, [string[]]$Argumentos = @(), [int]$Segundos = 30, [string]$Dir = '') {
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = $Exe
  $psi.Arguments = ($Argumentos | ForEach-Object {
      if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ }
    }) -join ' '
  $psi.UseShellExecute = $false
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.CreateNoWindow = $true
  if ($Dir) { $psi.WorkingDirectory = $Dir }
  try { $proc = [Diagnostics.Process]::Start($psi) }
  catch { return @{ Codigo = -1; Salida = "No se pudo ejecutar $Exe : $($_.Exception.Message)" } }
  $o = $proc.StandardOutput.ReadToEndAsync()
  $e = $proc.StandardError.ReadToEndAsync()
  if (-not $proc.WaitForExit($Segundos * 1000)) {
    try { $proc.Kill() } catch { }
    # Lo que llegó a escribir antes de colgarse también cuenta (p. ej. mysqld que se cuelga al cerrarse)
    $parcial = ''
    try { [void]$proc.WaitForExit(5000); if ($o.Wait(3000)) { $parcial += $o.Result }; if ($e.Wait(3000)) { $parcial += "`n" + $e.Result } } catch { }
    return @{ Codigo = -2; Salida = ("Tiempo agotado ($Segundos s)`n" + $parcial).Trim() }
  }
  return @{ Codigo = $proc.ExitCode; Salida = ($o.Result + "`n" + $e.Result).Trim() }
}

# Códigos de salida de Windows cuando falta una DLL (normalmente Visual C++)
$CodigosDll = @(-1073741515, -1073741701, -1073741511)

function Norm([string]$Ruta) {
  if (-not $Ruta) { return '' }
  return ($Ruta.Trim().Trim('"') -replace '/', '\').TrimEnd('\').ToLowerInvariant()
}

function Misma-Ruta([string]$A, [string]$B) {
  $a1 = Norm $A; $b1 = Norm $B
  if ($a1 -notmatch '^[a-z]:' -or $b1 -notmatch '^[a-z]:') { $a1 = $a1 -replace '^[a-z]:', ''; $b1 = $b1 -replace '^[a-z]:', '' }
  return ($a1 -eq $b1)
}

function Ruta-Abs([string]$Ruta, [string]$Desde) {
  if (-not $Ruta) { return $null }
  $r = $Ruta.Trim().Trim('"').Trim("'") -replace '/', '\'
  if ($r -match '^[A-Za-z]:\\') { return $r.TrimEnd('\') }
  if ($r.StartsWith('\')) { return ($X.Substring(0, 2) + $r).TrimEnd('\') }
  return (Join-Path $Desde $r).TrimEnd('\')
}

# Lee un valor de un .ini por sección (my.ini, properties.ini, xampp-control.ini)
function Ini-Valor([string]$Texto, [string]$Seccion, [string]$Clave) {
  if (-not $Texto) { return $null }
  $sec = ''; $val = $null
  $k = ($Clave -replace '_', '-')
  foreach ($l in ($Texto -split "`r?`n")) {
    $t = $l.Trim()
    if ($t -match '^\[(.+)\]$') { $sec = $Matches[1].Trim(); continue }
    if (-not $t -or $t -match '^[#;]') { continue }
    if ($sec -ieq $Seccion -and $t -match '^([^=]+?)\s*=\s*(.*)$') {
      if (($Matches[1].Trim() -replace '_', '-') -ieq $k) { $val = ($Matches[2] -replace '\s[#;].*$', '').Trim().Trim('"').Trim("'") }
    }
  }
  return $val
}

function Ini-Tiene([string]$Texto, [string]$Seccion, [string]$Clave) {
  if (-not $Texto) { return $false }
  $sec = ''
  $k = ($Clave -replace '_', '-')
  foreach ($l in ($Texto -split "`r?`n")) {
    $t = $l.Trim()
    if ($t -match '^\[(.+)\]$') { $sec = $Matches[1].Trim(); continue }
    if ($sec -ieq $Seccion -and $t -match '^([^=#;]+?)\s*(=|$)' -and (($Matches[1].Trim() -replace '_', '-') -ieq $k)) { return $true }
  }
  return $false
}

# Pone clave=valor en una sección (la crea si hace falta)
function Ini-Poner([string]$Texto, [string]$Seccion, [string]$Clave, [string]$Valor) {
  $lineas = New-Object System.Collections.ArrayList
  foreach ($l in ($Texto -split "`r?`n")) { [void]$lineas.Add($l) }
  $sec = ''; $hecho = $false; $finSec = -1; $vista = $false
  $k = ($Clave -replace '_', '-')
  for ($i = 0; $i -lt $lineas.Count; $i++) {
    $t = ([string]$lineas[$i]).Trim()
    if ($t -match '^\[(.+)\]$') {
      if ($sec -ieq $Seccion -and $finSec -lt 0) { $finSec = $i }
      $sec = $Matches[1].Trim()
      if ($sec -ieq $Seccion) { $vista = $true }
      continue
    }
    if ($sec -ieq $Seccion -and $t -match '^([^=#;]+?)\s*=' -and (($Matches[1].Trim() -replace '_', '-') -ieq $k)) {
      $lineas[$i] = "$Clave=$Valor"; $hecho = $true
    }
  }
  if (-not $hecho) {
    if ($finSec -ge 0) { $lineas.Insert($finSec, "$Clave=$Valor") }
    elseif ($vista) { [void]$lineas.Add("$Clave=$Valor") }
    else { [void]$lineas.Add("[$Seccion]"); [void]$lineas.Add("$Clave=$Valor") }
  }
  return ($lineas -join "`r`n")
}

# Quién está escuchando en un puerto TCP (sin depender del idioma de Windows)
function Quien-Escucha([int]$Puerto) {
  $ids = @{}
  foreach ($l in @(netstat.exe -ano)) {
    if ($l -match '^\s*TCP\s+\S+:(\d+)\s+(0\.0\.0\.0:0|\[::\]:0)\s+\S+\s+(\d+)\s*$' -and [int]$Matches[1] -eq $Puerto) {
      $ids[[int]$Matches[3]] = 1
    }
  }
  $res = @()
  foreach ($procId in $ids.Keys) {
    $pr = Get-CimInstance Win32_Process -Filter "ProcessId=$procId" -ErrorAction SilentlyContinue
    $svc = @(Get-CimInstance Win32_Service -Filter "ProcessId=$procId" -ErrorAction SilentlyContinue | ForEach-Object { $_.Name }) -join ', '
    $ruta = Ruta-De-Proceso $pr
    if ($procId -eq 4) {
      $web = @(Get-Service -Name W3SVC, WAS, MsDepSvc, 'ReportServer*', 'SQLServerReportingServices' -ErrorAction SilentlyContinue |
        Where-Object { $_.Status -eq 'Running' } | ForEach-Object { $_.DisplayName }) -join ', '
      $nombre = 'System (http.sys de Windows)'
      if ($web) { $nombre += " - servicios web en marcha: $web" } else { $nombre += ' - suele ser IIS, WebDAV o Reporting Services' }
    }
    elseif ($pr) { $nombre = $pr.Name } else { $nombre = '?' }
    $res += [pscustomobject]@{
      Pid = $procId; Nombre = $nombre; Ruta = $ruta; Servicios = $svc
      EsXampp = [bool]($ruta -and $ruta.StartsWith("$X\", [StringComparison]::OrdinalIgnoreCase))
    }
  }
  return $res
}

function Describir-Ocupantes($Lista) {
  return (($Lista | ForEach-Object {
        $s = "PID $($_.Pid): $($_.Nombre)"
        if ($_.Ruta) { $s += "  [$($_.Ruta)]" }
        if ($_.Servicios) { $s += "  (servicio: $($_.Servicios))" }
        $s
      }) -join "`n")
}

function Puerto-Libre([int[]]$Candidatos) {
  foreach ($c in $Candidatos) { if (-not @(Quien-Escucha $c).Count) { return $c } }
  return $null
}

function Esperar-Puerto([int]$Puerto, [Diagnostics.Process]$Proc, [int]$Segundos) {
  for ($i = 0; $i -lt $Segundos; $i++) {
    Start-Sleep -Seconds 1
    if ($Proc -and $Proc.HasExited) { return $false }
    if (@(Quien-Escucha $Puerto).Count) { return $true }
  }
  return $false
}

# Con WMI: Get-Process no da la ruta de los procesos que corren como servicio (SYSTEM)
function Procesos-Xampp([string]$Nombre) {
  return @(Get-CimInstance Win32_Process -Filter "Name='$Nombre.exe'" -ErrorAction SilentlyContinue | ForEach-Object {
      $r = Ruta-De-Proceso $_
      if ($r -and $r.StartsWith("$X\", [StringComparison]::OrdinalIgnoreCase)) { [pscustomobject]@{ Id = [int]$_.ProcessId; Path = $r } }
    })
}

# Ruta del ejecutable de un proceso (objeto Win32_Process). Si corre como servicio, WMI puede no darla:
# entonces se saca del servicio o de Get-Process
function Ruta-De-Proceso($Pr) {
  if (-not $Pr) { return '' }
  if ($Pr.ExecutablePath) { return [string]$Pr.ExecutablePath }
  $s = @(Get-CimInstance Win32_Service -Filter "ProcessId=$($Pr.ProcessId)" -ErrorAction SilentlyContinue | Select-Object -First 1)
  if ($s.Count -and $s[0].PathName) { return (Exe-De-Servicio $s[0].PathName) }
  try { $g = Get-Process -Id $Pr.ProcessId -ErrorAction Stop; if ($g.Path) { return [string]$g.Path } } catch { }
  return ''
}

function Exe-De-Servicio([string]$PathName) {
  if ($PathName -match '^\s*"([^"]+)"') { return $Matches[1] }
  if ($PathName -match '^\s*(.+?\.exe)') { return $Matches[1] }
  return $PathName
}

function Puertos-Listen([string]$Texto) {
  $r = @()
  if (-not $Texto) { return $r }
  foreach ($m in [regex]::Matches($Texto, '(?im)^\s*Listen\s+(?:\S+:)?(\d+)')) { $r += [int]$m.Groups[1].Value }
  return @($r | Select-Object -Unique)
}

# ¿Apache contesta solo a este PC? (todos los Listen con 127.0.0.1, localhost o ::1)
function Solo-Este-Pc([string]$Texto) {
  $l = @([regex]::Matches($Texto, '(?im)^\s*Listen\s+(\S+)') | ForEach-Object { $_.Groups[1].Value })
  if (-not $l.Count) { return $false }
  return -not @($l | Where-Object { $_ -notmatch '^(127\.0\.0\.1|localhost|\[::1\]):\d+$' }).Count
}

# PHP2Shell (CVE-2026-109618 y CVE-2026-109619, octubre de 2026): ejecutar código en el servidor sin contraseña.
# Devuelve $true si esa versión de PHP no lleva el arreglo. Lo que no se sabe leer no se da por malo.
function Php-Sin-Parche([string]$Version) {
  $m = [regex]::Match($Version, '(\d+)\.(\d+)\.(\d+)')
  if (-not $m.Success) { return $false }
  $rama = [int]$m.Groups[1].Value * 100 + [int]$m.Groups[2].Value
  $arreglado = @{ 802 = 35; 803 = 36; 804 = 27; 805 = 12 }
  if ($arreglado.ContainsKey($rama)) { return [int]$m.Groups[3].Value -lt $arreglado[$rama] }
  return $rama -lt 802
}

# Valores de config.inc.php de phpMyAdmin
function Pma-Valor([string]$Texto, [string]$Clave) {
  if (-not $Texto) { return $null }
  $rx = '(?im)^\s*\$cfg\[''Servers''\]\[\$i\]\[''' + $Clave + '''\]\s*=\s*(?:''([^'']*)''|"([^"]*)"|([\w.]+))\s*;'
  $ms = [regex]::Matches($Texto, $rx)
  if ($ms.Count -eq 0) { return $null }
  $m = $ms[$ms.Count - 1]
  return ($m.Groups[1].Value + $m.Groups[2].Value + $m.Groups[3].Value)
}

function Pma-Poner([string]$Clave, [string]$Valor) {
  $t = Leer $PmaConf
  if ($null -eq $t) { return }
  $rxLinea = '(?im)^(\s*\$cfg\[''Servers''\]\[\$i\]\[''' + $Clave + '''\]\s*=\s*)[^;\r\n]*;'
  $valorPhp = "'" + $Valor + "'"
  if ([regex]::IsMatch($t, $rxLinea)) {
    $n = [regex]::Replace($t, $rxLinea, [Text.RegularExpressions.MatchEvaluator]{ param($m) $m.Groups[1].Value + $valorPhp + ';' })
  }
  else {
    $rxHost = '(?im)^(\s*\$cfg\[''Servers''\]\[\$i\]\[''host''\]\s*=[^\r\n]*)'
    $nueva = '$cfg[''Servers''][$i][''' + $Clave + '''] = ' + $valorPhp + ';'
    $re = New-Object Text.RegularExpressions.Regex($rxHost)
    if ($re.IsMatch($t)) { $n = $re.Replace($t, [Text.RegularExpressions.MatchEvaluator]{ param($m) $m.Groups[1].Value + "`r`n" + $nueva }, 1) }
    else { $n = $t.TrimEnd() + "`r`n" + $nueva + "`r`n" }
  }
  if ($n -ne $t) { Guardar $PmaConf $n }
}

function Ctrl-Ini-Puerto([string]$Clave, [int]$Puerto) {
  $t = Leer $CtrlIni
  if ($null -eq $t) { return }
  $n = Ini-Poner $t 'ServicePorts' $Clave $Puerto
  if ($n -ne $t) { Guardar $CtrlIni $n }
}

# =====================================================================
#  Parar y copiar
# =====================================================================

function Parar-Apache {
  foreach ($s in @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue |
      Where-Object { $_.PathName -match 'httpd\.exe' -and (Exe-De-Servicio $_.PathName).StartsWith("$X\", [StringComparison]::OrdinalIgnoreCase) -and $_.State -eq 'Running' })) {
    Stop-Service -Name $s.Name -Force -ErrorAction SilentlyContinue
  }
  $habia = [bool](Procesos-Xampp 'httpd').Count
  foreach ($p in (Procesos-Xampp 'httpd')) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Seconds 1
  # Cerrado a la fuerza, Apache deja su httpd.pid: si no, la siguiente revisión lo da por «cerrado mal»
  if ($habia -and -not (Procesos-Xampp 'httpd').Count) { Remove-Item -LiteralPath "$ApDir\logs\httpd.pid" -Force -ErrorAction SilentlyContinue }
}

# mysqld se arranca SIEMPRE con su salida a un archivo: sin una salida de errores válida, MariaDB
# acaba escribiendo su log DENTRO de multi-master.info y al siguiente arranque se cierra
# («Failed to initialize multi master structures»). Comprobado en la MV de pruebas (10-dic).
function Lanzar-Mysqld([string]$Exe, $Argumentos, [string]$Dir) {
  $o = Join-Path $env:TEMP ('xampp-doctor-mysqld-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
  return (Start-Process -FilePath $Exe -ArgumentList $Argumentos -WorkingDirectory $Dir -WindowStyle Hidden -PassThru -RedirectStandardOutput "$o.out" -RedirectStandardError "$o.err")
}

# Apagado limpio sin contraseña: MariaDB en Windows espera la señal «MySQLShutdown<pid>» (como el
# servicio). Cerrarlo a la fuerza es lo que estropea Aria y multi-master.info.
function Apagar-Limpio([int]$IdProceso, [int]$Segundos = 40) {
  $enviada = $false
  foreach ($n in @("MySQLShutdown$IdProceso", "Global\MySQLShutdown$IdProceso")) {
    try { $e = [Threading.EventWaitHandle]::OpenExisting($n); [void]$e.Set(); $e.Close(); $enviada = $true; break } catch { }
  }
  if (-not $enviada) { return $false }
  for ($i = 0; $i -lt $Segundos; $i++) {
    if (-not (Get-Process -Id $IdProceso -ErrorAction SilentlyContinue)) { return $true }
    Start-Sleep -Seconds 1
  }
  return $false
}

function Parar-Mysql {
  foreach ($s in @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue |
      Where-Object { $_.PathName -match 'mysqld' -and (Exe-De-Servicio $_.PathName).StartsWith("$X\", [StringComparison]::OrdinalIgnoreCase) -and $_.State -eq 'Running' })) {
    Stop-Service -Name $s.Name -Force -ErrorAction SilentlyContinue
  }
  foreach ($p in (Procesos-Xampp 'mysqld')) { [void](Apagar-Limpio $p.Id) }
  if ((Procesos-Xampp 'mysqld').Count -and (Test-Path -LiteralPath $MysqlAdmin)) {
    [void](Ejecutar $MysqlAdmin @('-u', 'root', '-h', '127.0.0.1', '-P', "$PuertoMy", '--connect-timeout=5', 'shutdown') -Segundos 40)
    for ($i = 0; $i -lt 15 -and (Procesos-Xampp 'mysqld').Count; $i++) { Start-Sleep -Seconds 1 }
  }
  foreach ($p in (Procesos-Xampp 'mysqld')) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
  # Lo que escuche en el puerto de MySQL desde la carpeta de XAMPP (un mysqld colgado a medio cerrar
  # puede no salir buscándolo por nombre)
  foreach ($o in @(Ocupantes-Mysql)) {
    Stop-Process -Id $o.Pid -Force -ErrorAction SilentlyContinue
    [void](Ejecutar 'taskkill.exe' @('/F', '/T', '/PID', "$($o.Pid)") -Segundos 20)
  }
  Start-Sleep -Seconds 2
}

# Procesos de este XAMPP que tienen abierto el puerto de MySQL
function Ocupantes-Mysql {
  if (-not $PuertoMy) { return @() }
  return @(Quien-Escucha $PuertoMy | Where-Object { $_.EsXampp })
}

# Copia completa de la carpeta de datos (una vez por ejecución)
function Copia-Datos {
  if ($script:CopiaDatos) { return $true }
  if (-not (Test-Path -LiteralPath $DataDir)) { return $true }
  $dest = "$MyDir\data_copia_$TS"
  Escribir "        Copia de seguridad de los datos en $dest ..."
  $r = Ejecutar 'robocopy.exe' @($DataDir, $dest, '/E', '/R:1', '/W:1', '/NFL', '/NDL', '/NP', '/NJH') -Segundos 1800
  if ($r.Codigo -lt 0 -or $r.Codigo -ge 8) {
    Escribir "        ERROR en la copia de seguridad, no toco los datos: $($r.Salida)" 'Red'
    return $false
  }
  $script:CopiaDatos = $dest
  return $true
}

function Preparar-Datos {
  Parar-Mysql
  return (Copia-Datos)
}

# Lee lo que se ha añadido a un archivo desde una posición (aunque otro programa lo tenga abierto)
function Leer-Desde([string]$Ruta, [long]$Desde) {
  if (-not (Test-Path -LiteralPath $Ruta)) { return '' }
  try {
    $fs = New-Object IO.FileStream($Ruta, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
    try {
      if ($fs.Length -lt $Desde) { $Desde = 0 }
      [void]$fs.Seek($Desde, [IO.SeekOrigin]::Begin)
      $sr = New-Object IO.StreamReader($fs, $Latin1)
      return $sr.ReadToEnd()
    } finally { $fs.Dispose() }
  } catch { return '' }
}

# ¿Contesta MySQL en ese puerto? mysqladmin ping da 0 si responde; un "acceso denegado" o
# "host no permitido" también es una respuesta (el servidor está vivo)
function Mysql-Responde([int]$Puerto) {
  if (-not (Test-Path -LiteralPath $MysqlAdmin)) { return [bool](@(Quien-Escucha $Puerto).Count) }
  $r = Ejecutar $MysqlAdmin @('-u', 'root', '-h', '127.0.0.1', '-P', "$Puerto", '--connect-timeout=3', 'ping') -Segundos 10
  return [bool]($r.Codigo -eq 0 -or $r.Salida -match '1045|1130|Access denied|not allowed to connect')
}

# Arranca mysqld y espera a que conteste de verdad (en Windows su log en archivo llega con retraso,
# así que no sirve para saber si ya está listo). Devuelve @{ Ok; Proc; Texto }
function Arranque-Prueba([int]$Segundos = 60) {
  $antes = 0
  if (Test-Path -LiteralPath $LogErr) { $antes = (Get-Item -LiteralPath $LogErr).Length }
  try { $p = Lanzar-Mysqld $Mysqld @("--defaults-file=`"$MyIni`"", '--standalone') $X }
  catch { return @{ Ok = $false; Proc = $null; Texto = $_.Exception.Message } }
  $socket = -1
  Write-Host '        (esperando a MySQL, puede tardar hasta un minuto: no cierres la ventana) ' -NoNewline
  for ($i = 0; $i -lt $Segundos; $i++) {
    Start-Sleep -Seconds 1
    Write-Host '.' -NoNewline
    if ($p.HasExited -or (Leer-Desde $LogErr $antes) -match '\[ERROR\] Aborting') {
      for ($j = 0; $j -lt 5 -and -not $p.HasExited; $j++) { Start-Sleep -Seconds 1 }
      Write-Host ''
      return @{ Ok = $false; Proc = $p; Texto = (Leer-Desde $LogErr $antes) }
    }
    if (@(Quien-Escucha $PuertoMy).Count) {
      if ($socket -lt 0) { $socket = $i }
      if (Mysql-Responde $PuertoMy) {
        Start-Sleep -Seconds 2
        Write-Host ''
        if ($p.HasExited) { return @{ Ok = $false; Proc = $p; Texto = (Leer-Desde $LogErr $antes) } }
        return @{ Ok = $true; Proc = $p; Texto = (Leer-Desde $LogErr $antes) }
      }
      # Arrancando bien contesta en 1-2 s tras abrir el puerto; si en 15 s no, está colgado
      if (($i - $socket) -ge 15) { break }
    }
  }
  Write-Host ''
  $txt = Leer-Desde $LogErr $antes
  if ($socket -ge 0) { return @{ Ok = $false; Proc = $p; Texto = ($txt + "`n(Se queda a medio arrancar: abre el puerto pero no contesta)") } }
  return @{ Ok = $false; Proc = $p; Texto = ($txt + "`n(No llega a abrir el puerto en $Segundos s)") } 
}

# =====================================================================
#  Arreglos (se ejecutan solo en modo reparar)
# =====================================================================

$ArregloReubicar = {
  param($d)
  $viejo = ($d.Viejo.TrimEnd('\', '/') -replace '/', '\')
  $nuevo = $X
  $pat = '(?i)' + ([regex]::Escape($viejo) -replace '\\\\', '[\\/]') + '(?=[\\/"''\s;]|$)'
  $archivos = @()
  if (Test-Path -LiteralPath "$ApDir\conf") {
    $archivos += @(Get-ChildItem -LiteralPath "$ApDir\conf" -Recurse -File -ErrorAction SilentlyContinue |
      Where-Object { $_.Extension -eq '.conf' } | ForEach-Object { $_.FullName })
  }
  $archivos += @($PhpIni, $MyIni, $PropIni, $PmaConf, "$X\sendmail\sendmail.ini", "$PhpDir\pear.ini")
  foreach ($f in $archivos) {
    $t = Leer $f
    if ($null -eq $t) { continue }
    $n = [regex]::Replace($t, $pat, [Text.RegularExpressions.MatchEvaluator]{
        param($m)
        if ($m.Value.Contains('/')) { return ($nuevo -replace '\\', '/') }
        return $nuevo
      })
    if ($n -ne $t) { Guardar $f $n }
  }
}

$ArregloVc = {
  param($d)
  if (-not (Confirmar 'Descargar e instalar Visual C++ 2015-2022 (x64) desde microsoft.com?' -Preguntar)) { Escribir '        Saltado.'; return }
  $dest = Join-Path $env:TEMP 'vc_redist.x64.exe'
  try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri 'https://aka.ms/vs/17/release/vc_redist.x64.exe' -OutFile $dest -UseBasicParsing -TimeoutSec 300
  }
  catch {
    Escribir "        No se pudo descargar (¿sin internet?): $($_.Exception.Message)" 'Red'
    Escribir '        Descárgalo a mano de https://aka.ms/vs/17/release/vc_redist.x64.exe e instálalo.'
    return
  }
  $r = Ejecutar $dest @('/install', '/quiet', '/norestart') -Segundos 600
  switch ($r.Codigo) {
    0 { Escribir '        Visual C++ instalado.' 'Green' }
    3010 { Escribir '        Visual C++ instalado. Hay que REINICIAR el equipo.' 'Yellow' }
    1638 { Escribir '        Ya había una versión igual o más nueva.' }
    default { Escribir "        El instalador terminó con código $($r.Codigo)." 'Red' }
  }
}

$ArregloPermisos = {
  param($d)
  New-Item -ItemType Directory -Force -Path $DirCopias | Out-Null
  [void](Ejecutar 'icacls.exe' @($X, '/save', "$DirCopias\permisos-originales.acl", '/C', '/Q') -Segundos 120)
  $r = Ejecutar 'icacls.exe' @($X, '/grant', '*S-1-5-32-545:(OI)(CI)M', '/C', '/Q') -Segundos 900
  if ($r.Codigo -eq 0) { Escribir "        Los usuarios del equipo ya pueden modificar $X (permisos anteriores guardados en $DirCopias)." }
  else { Escribir "        icacls dio un error: $($r.Salida)" 'Red' }
}

$ArregloSoloLectura = {
  param($d)
  foreach ($f in $d.Archivos) {
    $i = Get-Item -LiteralPath $f -ErrorAction SilentlyContinue
    if ($i -and $i.IsReadOnly) { $i.IsReadOnly = $false; Escribir "        quitado 'solo lectura': $f" }
  }
}

$ArregloCrearCarpeta = {
  param($d)
  New-Item -ItemType Directory -Force -Path $d.Ruta | Out-Null
  Escribir "        creada: $($d.Ruta)"
}

$ArregloBorrarServicio = {
  param($d)
  Stop-Service -Name $d.Nombre -Force -ErrorAction SilentlyContinue
  $r = Ejecutar 'sc.exe' @('delete', $d.Nombre)
  Escribir "        sc delete $($d.Nombre): $($r.Salida)"
}

# Un servicio de Windows arranca desde C:\Windows\System32: las rutas de my.ini sin letra de unidad
# (/xampp/mysql/data, como en XAMPP portable) apuntan entonces a C: y MySQL no encuentra sus datos
$ClavesRutaMy = 'basedir|datadir|tmpdir|plugin[-_]dir|log[-_]error|pid[-_]file|innodb[-_]data[-_]home[-_]dir|innodb[-_]log[-_]group[-_]home[-_]dir|general[-_]log[-_]file|slow[-_]query[-_]log[-_]file'
function RutasSinUnidad-My { return @((Leer $MyIni) -split "`r?`n" | Where-Object { $_ -match "^\s*($ClavesRutaMy)\s*=\s*`"?[\\/][^\\/]" }) }

$ArregloRutasUnidad = {
  param($d)
  $u = $X.Substring(0, 2)
  $t = Leer $MyIni
  $n = [regex]::Replace($t, "(?m)^(\s*(?:$ClavesRutaMy)\s*=\s*`"?)([\\/][^\\/])", { param($m) $m.Groups[1].Value + $u + $m.Groups[2].Value })
  if ($n -ne $t) { Guardar $MyIni $n; Escribir "        Rutas de my.ini con la unidad $u delante." }
  & $ArregloArrancarServicio $d
}

# Servicio de XAMPP en automático pero parado: se arranca y, si falla, se dice por qué (visor de eventos)
$ArregloArrancarServicio = {
  param($d)
  $t0 = Get-Date
  try { Start-Service -Name $d.Nombre -ErrorAction Stop } catch { }
  Start-Sleep -Seconds 3
  if ((Get-Service -Name $d.Nombre -ErrorAction SilentlyContinue).Status -eq 'Running') {
    Escribir "        servicio $($d.Nombre) en marcha." 'Green'
    if ($script:SvcAlEmpezar -notcontains $d.Nombre) { $script:SvcAlEmpezar = @($script:SvcAlEmpezar) + $d.Nombre }
    return
  }
  $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $t0 } -MaxEvents 6 -ErrorAction SilentlyContinue | Where-Object { $_.Level -le 2 } | ForEach-Object { ($_.Message -split "`r?`n")[0] })
  Escribir "        El servicio $($d.Nombre) sigue sin arrancar. $($ev -join ' | ')" 'Red'
}

$ArregloPuertoApache = {
  param($d)
  $nuevo = Puerto-Libre $d.Candidatos
  if (-not $nuevo) { Escribir '        No encuentro ningún puerto libre de los previstos.' 'Red'; return }
  $viejo = $d.Puerto
  foreach ($f in $d.Archivos) {
    $t = Leer $f
    if ($null -eq $t) { continue }
    $n = [regex]::Replace($t, "(?im)^(\s*Listen\s+(?:\S+:)?)$viejo\b", "`${1}$nuevo")
    $n = [regex]::Replace($n, "(?im)^(\s*ServerName\s+\S+?:)$viejo\b", "`${1}$nuevo")
    $n = [regex]::Replace($n, "(?i)(<VirtualHost\s+[^>]*:)$viejo\b", "`${1}$nuevo")
    if ($n -ne $t) { Guardar $f $n }
  }
  Ctrl-Ini-Puerto $d.ClaveCtrl $nuevo
  if ($d.ClaveCtrl -eq 'Apache') { Escribir "        Apache usará el puerto ${nuevo}: la web será http://localhost:$nuevo/" 'Green' }
  else { Escribir "        HTTPS usará el puerto ${nuevo}: https://localhost:$nuevo/" 'Green' }
}

$ArregloPuertoMysql = {
  param($d)
  $cands = @(3307, 3308, 3309, 3310, 3311, 3312) | Where-Object { $_ -ne $PuertoMy }
  $nuevo = Puerto-Libre $cands
  if (-not $nuevo) { Escribir '        No encuentro ningún puerto libre de los previstos.' 'Red'; return }
  Parar-Mysql
  $t = Leer $MyIni
  $n = Ini-Poner $t 'mysqld' 'port' $nuevo
  $n = Ini-Poner $n 'client' 'port' $nuevo
  if ($n -ne $t) { Guardar $MyIni $n }
  Pma-Poner 'port' "$nuevo"
  Ctrl-Ini-Puerto 'MySQL' $nuevo
  $script:PuertoMy = $nuevo
  Escribir "        MySQL de XAMPP usará el puerto $nuevo. phpMyAdmin ya está ajustado." 'Green'
  Escribir "        En vuestro PHP: new mysqli('localhost', 'root', '', 'base', $nuevo);"
}

$ArregloUnificarPuertos = {
  param($d)
  $t = Leer $MyIni
  if ($null -ne $t) {
    $n = Ini-Poner $t 'client' 'port' $PuertoMy
    if ($n -ne $t) { Guardar $MyIni $n }
  }
  Pma-Poner 'port' "$PuertoMy"
  Ctrl-Ini-Puerto 'MySQL' $PuertoMy
}

$ArregloCtrlIni = {
  param($d)
  foreach ($k in $d.Puertos.Keys) { Ctrl-Ini-Puerto $k $d.Puertos[$k] }
}

$ArregloDatosPerdidos = {
  param($d)
  $c = @($d.Candidatas)
  if ($c.Count) {
    Escribir '        Carpetas que parecen datos de MySQL:'
    for ($i = 0; $i -lt $c.Count; $i++) { Escribir ("          {0}) {1}" -f ($i + 1), $c[$i]) }
    $sel = Read-Host '        Número de la que debe volver a ser "data" (Intro = ninguna)'
    if ($sel -match '^\d+$' -and [int]$sel -ge 1 -and [int]$sel -le $c.Count) {
      $origen = $c[[int]$sel - 1]
      $r = Ejecutar 'robocopy.exe' @($origen, $DataDir, '/E', '/R:1', '/W:1', '/NFL', '/NDL', '/NP', '/NJH') -Segundos 1800
      if ($r.Codigo -ge 0 -and $r.Codigo -lt 8) { Escribir "        Copiada $origen -> $DataDir (la original sigue ahí)." 'Green' }
      else { Escribir "        Error al copiar: $($r.Salida)" 'Red' }
      return
    }
  }
  if (Test-Path -LiteralPath "$MyDir\backup\mysql") {
    if (Confirmar 'Crear una carpeta data nueva desde mysql\backup (MySQL arrancará, pero SIN vuestras bases)?' -Preguntar) {
      $r = Ejecutar 'robocopy.exe' @("$MyDir\backup", $DataDir, '/E', '/R:1', '/W:1', '/NFL', '/NDL', '/NP', '/NJH') -Segundos 600
      if ($r.Codigo -ge 0 -and $r.Codigo -lt 8) { Escribir '        Carpeta data creada desde la copia de fábrica.' 'Green' }
    }
  }
}

$ArregloReplica = {
  param($d)
  if (-not (Preparar-Datos)) { return }
  $mm = Join-Path $DataDir 'multi-master.info'
  if (Test-Path -LiteralPath $mm) { [IO.File]::WriteAllText($mm, '') ; Escribir '        multi-master.info vaciado.' }
  $n = 0
  foreach ($f in @(Get-ChildItem -LiteralPath $DataDir -File -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -like 'master-*.info' -or $_.Name -like 'mysql-relay-bin-*' -or $_.Name -like 'relay-log-*' })) {
    Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
    $n++
  }
  Escribir "        Borrados $n archivos de réplica sobrantes."
}

$ArregloAria = {
  param($d)
  if (-not (Preparar-Datos)) { return }
  foreach ($f in @(Get-ChildItem -LiteralPath $DataDir -File -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -like 'aria_log.*' -or $_.Name -eq 'aria_log_control' })) {
    Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
    Escribir "        borrado $($f.Name) (MariaDB lo vuelve a crear)"
  }
  Escribir '        Al arrancar, MariaDB revisa y repara sola las tablas Aria marcadas como dañadas.'
}

# Tablas de permisos de MySQL (dónde están los usuarios y lo que puede hacer cada uno)
$TablasPermisos = @('global_priv', 'db', 'tables_priv', 'columns_priv', 'procs_priv', 'proxies_priv', 'roles_mapping')

function Quitar-AriaLog([string]$Dir) {
  foreach ($f in @(Get-ChildItem -LiteralPath $Dir -File -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -like 'aria_log.*' -or $_.Name -eq 'aria_log_control' })) {
    Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
  }
}

# Repara las tablas Aria/MyISAM de la base mysql con el propio MariaDB ($m = Mysqld-Aparte, sin cargar
# permisos). REPAIR ... USE_FRM rehace el índice (.MAI) desde la definición (.frm) y los datos (.MAD):
# recupera los usuarios aunque la cabecera del .MAI esté destrozada, cosa que aria_chk no puede
# (comprobado en la MV de pruebas, 10-dic). Devuelve @{ Ok; Reparadas; Salida }
function Reparar-TablasServidor($m) {
  $base = @('-u', 'root', '-h', '127.0.0.1', '-P', "$($m.Puerto)", '-N')
  $dir = Join-Path $m.Datos 'mysql'
  $tablas = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue |
      Where-Object { @('.mai', '.mad', '.myi', '.myd') -contains $_.Extension.ToLowerInvariant() } |
      ForEach-Object { $_.BaseName } | Sort-Object -Unique)
  if (-not $tablas.Count) { return @{ Ok = $true; Reparadas = @(); Salida = '' } }
  $lista = ($tablas | ForEach-Object { "mysql.``$_``" }) -join ', '
  $estado = {
    $c = Ejecutar $MysqlCli ($base + @('-e', "CHECK TABLE $lista;")) -Segundos 300
    $bien = @{}
    foreach ($l in ($c.Salida -split "`r?`n")) {
      $col = $l -split "`t"
      if ($col.Count -ge 4 -and $col[2] -eq 'status' -and $col[3] -eq 'OK') { $bien[($col[0] -replace '^mysql\.', '')] = $true }
    }
    return @{ Malas = @($tablas | Where-Object { -not $bien[$_] }); Salida = $c.Salida }
  }
  $e = & $estado
  $salida = "--- CHECK TABLE (antes) ---`n" + $e.Salida
  $malas = $e.Malas
  if (-not $malas.Count) { return @{ Ok = $true; Reparadas = @(); Salida = $salida } }
  foreach ($t in $malas) {
    $r = Ejecutar $MysqlCli ($base + @('-e', "REPAIR TABLE mysql.``$t``;")) -Segundos 300
    $salida += "`n--- REPAIR TABLE $t ---`n" + $r.Salida
    if ($r.Salida -notmatch "`tstatus`tOK") {
      $r = Ejecutar $MysqlCli ($base + @('-e', "REPAIR TABLE mysql.``$t`` USE_FRM;")) -Segundos 300
      $salida += "`n--- REPAIR TABLE $t USE_FRM ---`n" + $r.Salida
    }
  }
  $e = & $estado
  $salida += "`n--- CHECK TABLE (después) ---`n" + $e.Salida
  return @{ Ok = (-not $e.Malas.Count); Reparadas = @($malas | Where-Object { $e.Malas -notcontains $_ }); Salida = $salida }
}

# Antes de reponer las tablas internas de fábrica: guarda los usuarios de MySQL y sus permisos en un
# .sql. Lee las tablas de permisos de $Origen sobre una copia de fábrica en TEMP, así que sirve aunque
# InnoDB o el resto de data estén rotos, y las repara si hace falta. Una vez por ejecución.
function Guardar-Usuarios([string]$Origen) {
  if ($script:UsuariosSql) { return }
  $bk = "$MyDir\backup"
  if (-not (Test-Path -LiteralPath "$bk\mysql") -or -not (Test-Path -LiteralPath $MysqlDump)) { return }
  [void](New-Item -ItemType Directory -Path $DirRegistros -Force)
  $t = Join-Path $env:TEMP "xampp-doctor-usuarios-$TS"
  if (Test-Path -LiteralPath $t) { Remove-Item -LiteralPath $t -Recurse -Force -ErrorAction SilentlyContinue }
  [void](Ejecutar 'robocopy.exe' @($bk, $t, '/E', '/R:1', '/W:1', '/NFL', '/NDL', '/NP', '/NJH') -Segundos 600)
  # Los datos de los usuarios (.MAI/.MAD) son los de este equipo; la definición (.frm), la de fábrica
  foreach ($tab in $TablasPermisos) {
    foreach ($ext in @('.MAI', '.MAD')) {
      $f = Join-Path $Origen "mysql\$tab$ext"
      if (Test-Path -LiteralPath $f) { Copy-Item -LiteralPath $f -Destination (Join-Path $t "mysql\$tab$ext") -Force }
    }
  }
  Get-ChildItem -LiteralPath $t -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { if ($_.IsReadOnly) { $_.IsReadOnly = $false } }
  Quitar-AriaLog $t
  $chk = "$MyDir\bin\aria_chk.exe"
  if (Test-Path -LiteralPath $chk) {
    foreach ($tab in $TablasPermisos) {
      $f = Join-Path $t "mysql\$tab.MAI"
      if (Test-Path -LiteralPath $f) { [void](Ejecutar $chk @('--zerofill', '-f', $f) -Segundos 120 -Dir $t) }
    }
    Quitar-AriaLog $t
  }
  $sql = Join-Path $DirRegistros 'usuarios-mysql.sql'
  $hechos = @()
  $ok = $false
  $m = Mysqld-Aparte $MyDir (Join-Path $DirRegistros 'mysqld-guardar-usuarios.log') $t
  if ($m) {
    $rt = Reparar-TablasServidor $m
    Detalle '--- tablas de permisos de este equipo (para guardar los usuarios) ---'
    Detalle $rt.Salida
    $d = Ejecutar $MysqlDump (@('-u', 'root', '-h', '127.0.0.1', '-P', "$($m.Puerto)", '--default-character-set=utf8mb4',
        '--no-create-info', '--replace', '--skip-triggers', '--skip-comments', '--skip-add-locks', '--skip-disable-keys',
        '--skip-lock-tables', "--result-file=$sql", 'mysql') + $TablasPermisos) -Segundos 120
    $u = Ejecutar $MysqlCli @('-u', 'root', '-h', '127.0.0.1', '-P', "$($m.Puerto)", '-N', '-e',
      "SELECT CONCAT(User, '@', Host) FROM mysql.global_priv WHERE User NOT IN ('root', 'pma', '', 'mariadb.sys');") -Segundos 30
    Parar-Aparte $m
    if ($d.Codigo -ne 0) { Detalle "--- mysqldump de usuarios: código $($d.Codigo) ---"; Detalle $d.Salida }
    $ok = ($d.Codigo -eq 0 -and $u.Codigo -eq 0 -and (Test-Path -LiteralPath $sql) -and (Leer $sql) -match 'REPLACE INTO')
    if ($ok) { $hechos = @($u.Salida -split "`r?`n" | Where-Object { $_ -match '@' }) }
  }
  Remove-Item -LiteralPath $t -Recurse -Force -ErrorAction SilentlyContinue
  if ($ok) {
    $script:UsuariosSql = $sql
    $script:UsuariosHechos = $hechos
    if ($hechos.Count) { Escribir "        Guardo los usuarios de MySQL creados a mano ($($hechos -join ', ')) para volver a ponerlos." }
    else { Escribir '        Guardo los usuarios de MySQL (no hay ninguno creado a mano aparte de root) para volver a ponerlos.' }
  }
  else {
    Escribir '        No he podido leer los usuarios de MySQL (la tabla está destrozada): vuelven a los de fábrica.' 'Yellow'
    Escribir '        Si alguien había creado usuarios a mano (no root), habrá que volver a crearlos.' 'Yellow'
  }
}

# Vuelve a poner los usuarios guardados por Guardar-Usuarios (MySQL parado)
function Reponer-Usuarios {
  if (-not $script:UsuariosSql -or -not (Test-Path -LiteralPath $script:UsuariosSql)) { return }
  Parar-Mysql
  $m = Mysqld-Aparte $MyDir (Join-Path $DirRegistros "mysqld-reponer-usuarios-$((Get-Date).ToString('HHmmss')).log")
  if (-not $m) { Escribir "        No he podido volver a poner los usuarios de MySQL: están guardados en $($script:UsuariosSql)" 'Yellow'; return }
  # Con --skip-grant-tables se escribe directamente en las tablas: al arrancar normal ya están
  # El .sql de mysqldump no dice la base (USE): va con -D mysql. Los errores de «source» no cambian el
  # código de salida de mysql.exe, así que se miran en la salida y se comprueba que los usuarios están.
  $base = @('-u', 'root', '-h', '127.0.0.1', '-P', "$($m.Puerto)", '--default-character-set=utf8mb4', '-D', 'mysql')
  $r = Ejecutar $MysqlCli ($base + @('-e', ('source ' + ($script:UsuariosSql -replace '\\', '/')))) -Segundos 120
  $faltan = @()
  if ($r.Codigo -eq 0 -and $r.Salida -notmatch 'ERROR') {
    $v = Ejecutar $MysqlCli ($base + @('-N', '-e', "SELECT CONCAT(User, '@', Host) FROM mysql.global_priv;")) -Segundos 30
    $hay = @($v.Salida -split "`r?`n")
    $faltan = @($script:UsuariosHechos | Where-Object { $hay -notcontains $_ })
  }
  Parar-Aparte $m
  if ($r.Codigo -eq 0 -and $r.Salida -notmatch 'ERROR' -and -not $faltan.Count) {
    if ($script:UsuariosHechos.Count) { Escribir "        Vuelven a estar los usuarios de MySQL que había: $($script:UsuariosHechos -join ', ')" 'Green' }
    else { Escribir '        Usuarios de MySQL como estaban.' 'Green' }
  }
  else {
    Escribir "        No he podido volver a poner los usuarios de MySQL: están guardados en $($script:UsuariosSql)" 'Yellow'
    Detalle '--- reponer usuarios ---'; Detalle $r.Salida
  }
}

# Tablas internas (base "mysql") dañadas: aria_chk y, si no basta, reponerlas de mysql\backup
$ArregloSistema = {
  param($d)
  if (-not (Preparar-Datos)) { return }
  $sis = Join-Path $DataDir 'mysql'
  $chk = "$MyDir\bin\aria_chk.exe"
  # Forzar = ya se reparó y siguen dañadas: directamente a reponer de fábrica
  $forzar = ($d -is [hashtable] -and $d.Forzar)
  if (-not $forzar) {
  foreach ($f in @(Get-ChildItem -LiteralPath $DataDir -File -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -like 'aria_log.*' -or $_.Name -eq 'aria_log_control' })) {
    Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
    Escribir "        borrado $($f.Name) (MariaDB lo vuelve a crear)"
  }
  # Paso 1: reparar con aria_chk
  $mai = @(Get-ChildItem -LiteralPath $sis -Filter '*.MAI' -File -ErrorAction SilentlyContinue)
  if ((Test-Path -LiteralPath $chk) -and $mai.Count) {
    Escribir "        Reparando $($mai.Count) tablas internas con aria_chk..."
    Detalle '--- aria_chk -r ---'
    foreach ($m in $mai) {
      $r = Ejecutar $chk @("--datadir=$DataDir", '-r', '-f', $m.FullName) -Segundos 120 -Dir $DataDir
      if ($r.Salida -match 'unknown (option|variable)') { $r = Ejecutar $chk @('-r', '-f', $m.FullName) -Segundos 120 -Dir $DataDir }
      if ($r.Codigo -ne 0) {
        # p. ej. "aria_sort_buffer_size is too small": el modo seguro no ordena en memoria
        $r2 = Ejecutar $chk @('-o', '-f', $m.FullName) -Segundos 300 -Dir $DataDir
        Detalle "[$($m.Name)] con -o: código $($r2.Codigo)"
        if ($r2.Codigo -eq 0) { $r = $r2 }
      }
      Detalle "[$($m.Name)] código $($r.Codigo)"
      if ($r.Codigo -ne 0) { Detalle $r.Salida }
    }
    # Sin los aria_log de antes, MariaDB las ve «de otro sistema» (CHECK TABLE: «must be zerofilled»)
    foreach ($m in $mai) { [void](Ejecutar $chk @('--zerofill', '-f', $m.FullName) -Segundos 120 -Dir $DataDir) }
    # aria_chk puede dejar su propio aria_log_control: lo quito para que MariaDB empiece limpio
    foreach ($f in @(Get-ChildItem -LiteralPath $DataDir -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like 'aria_log.*' -or $_.Name -eq 'aria_log_control' })) {
      Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
    }
  }
  Escribir '        Probando si MySQL arranca ya...'
  $a = Arranque-Prueba 60
  $sano = $a.Ok -and (Login-Sano)
  Parar-Mysql
  if ($sano) { Escribir '        MySQL arranca y deja entrar: tablas internas reparadas.' 'Green'; return }
  if ($a.Ok) { Escribir '        MySQL arranca, pero sigue sin dejar entrar a root.' 'Yellow' }
  Escribir '        Sigue sin funcionar:' 'Yellow'
  if ($a.Texto) { @($a.Texto -split "`r?`n" | Where-Object { $_ -match '\[ERROR\]' } | Select-Object -Last 3) | ForEach-Object { Escribir "          $_" } }
  # Paso 1b: que las repare el propio MySQL (rehace el índice desde los datos: no se pierden usuarios)
  Escribir '        Reparándolas con el propio MySQL (rehace lo roto a partir de los datos)...'
  [void](New-Item -ItemType Directory -Path $DirRegistros -Force)
  Quitar-AriaLog $DataDir
  $m = Mysqld-Aparte $MyDir (Join-Path $DirRegistros "mysqld-reparar-$((Get-Date).ToString('HHmmss')).log")
  if ($m) {
    $rt = Reparar-TablasServidor $m
    Parar-Aparte $m
    Detalle '--- reparación de las tablas internas con MySQL ---'
    Detalle $rt.Salida
    if ($rt.Reparadas.Count) { Escribir "        Reparadas: $($rt.Reparadas -join ', ')" }
    $a = Arranque-Prueba 60
    $sano = $a.Ok -and (Login-Sano)
    Parar-Mysql
    if ($sano) { Escribir '        MySQL arranca y deja entrar: tablas internas reparadas sin perder usuarios.' 'Green'; return }
    Escribir '        Sigue sin funcionar.' 'Yellow'
  }
  else { Escribir '        MySQL no llega a arrancar ni sin cargar usuarios.' 'Yellow' }
  }

  # Paso 2: reponer las tablas internas de fábrica (solo Aria/MyISAM; las .ibd no, que van atadas al ibdata1)
  $bk = "$MyDir\backup\mysql"
  if (-not (Test-Path -LiteralPath $bk)) { Escribir '        No existe mysql\backup\mysql: no puedo reponerlas. Trae el informe.' 'Red'; return }
  Escribir '        Puedo reponer las tablas internas desde la copia de fábrica de XAMPP (mysql\backup).'
  Escribir '        Vuestras bases (formulario, etc.) NO se tocan. Antes guardo los usuarios de MySQL'
  Escribir '        para volver a ponerlos después.'
  Guardar-Usuarios $DataDir
  if (-not (Confirmar '¿Reponer las tablas internas de fábrica?')) { Escribir '        Saltado.'; return }
  $ext = @('.frm', '.mai', '.mad', '.myi', '.myd', '.trg', '.trn', '.csm', '.csv', '.opt')
  $n = 0
  foreach ($f in @(Get-ChildItem -LiteralPath $bk -File -ErrorAction SilentlyContinue |
      Where-Object { $ext -contains $_.Extension.ToLowerInvariant() })) {
    $dest = Join-Path $sis $f.Name
    if (Test-Path -LiteralPath $dest) { (Get-Item -LiteralPath $dest).IsReadOnly = $false }
    Copy-Item -LiteralPath $f.FullName -Destination $dest -Force
    $n++
  }
  foreach ($f in @(Get-ChildItem -LiteralPath $DataDir -File -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -like 'aria_log.*' -or $_.Name -eq 'aria_log_control' })) {
    Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
  }
  Escribir "        Repuestos $n archivos de mysql\backup\mysql en data\mysql."
  # Vienen de "otro sistema" (la copia de fábrica): zerofill las deja listas para este
  if (Test-Path -LiteralPath $chk) {
    foreach ($m in @(Get-ChildItem -LiteralPath $sis -Filter '*.MAI' -File -ErrorAction SilentlyContinue)) {
      [void](Ejecutar $chk @('--zerofill', '-f', $m.FullName) -Segundos 120 -Dir $DataDir)
    }
    foreach ($f in @(Get-ChildItem -LiteralPath $DataDir -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like 'aria_log.*' -or $_.Name -eq 'aria_log_control' })) {
      Remove-Item -LiteralPath $f.FullName -Force -ErrorAction SilentlyContinue
    }
  }
  $a = Arranque-Prueba 60
  $sano = $a.Ok -and (Login-Sano)
  Parar-Mysql
  if ($sano) { Escribir '        MySQL arranca y deja entrar: tablas internas repuestas.' 'Green'; Reponer-Usuarios; return }
  # Último escalón: la restauración oficial de XAMPP (data_old se conserva entera)
  Escribir '        Sigue sin funcionar: paso a la restauración oficial de XAMPP.' 'Yellow'
  & $ArregloRestaurar $d
  Parar-Mysql
  $a = Arranque-Prueba 60
  $sano = $a.Ok -and (Login-Sano)
  Parar-Mysql
  if ($sano) { Escribir '        MySQL arranca y deja entrar tras la restauración oficial.' 'Green' }
  else { Escribir '        Sigue sin funcionar. Trae el informe (la copia de los datos está a salvo).' 'Red' }
}

# El arreglo "oficial" de XAMPP para MySQL que no arranca
$ArregloRestaurar = {
  param($d)
  $bk = "$MyDir\backup"
  if (-not (Test-Path -LiteralPath "$bk\mysql")) { Escribir '        No existe mysql\backup: no puedo hacer este arreglo.' 'Red'; return }
  Escribir '        Esto renombra data a data_old, crea data desde la copia de fábrica (mysql\backup)'
  Escribir '        y vuelve a meter vuestras bases y el ibdata1. Los usuarios de MySQL los guardo antes'
  Escribir '        y los vuelvo a poner al final.'
  if (-not (Confirmar '¿Hacer la restauración?')) { Escribir '        Saltado.'; return }
  if (-not (Preparar-Datos)) { return }
  Guardar-Usuarios $DataDir
  $viejo = "$MyDir\data_old_$TS"
  try { Rename-Item -LiteralPath $DataDir -NewName (Split-Path -Leaf $viejo) -ErrorAction Stop }
  catch { Escribir "        No se pudo renombrar data (¿algún programa la tiene abierta?): $($_.Exception.Message)" 'Red'; return }
  [void](Ejecutar 'robocopy.exe' @($bk, $DataDir, '/E', '/R:1', '/W:1', '/NFL', '/NDL', '/NP', '/NJH') -Segundos 600)
  $sistema = @('mysql', 'performance_schema', 'phpmyadmin', 'test')
  foreach ($dir in @(Get-ChildItem -LiteralPath $viejo -Directory -ErrorAction SilentlyContinue |
      Where-Object { $sistema -notcontains $_.Name.ToLowerInvariant() })) {
    [void](Ejecutar 'robocopy.exe' @($dir.FullName, (Join-Path $DataDir $dir.Name), '/E', '/R:1', '/W:1', '/NFL', '/NDL', '/NP', '/NJH') -Segundos 1800)
    Escribir "        recuperada la base: $($dir.Name)"
  }
  if (Test-Path -LiteralPath "$viejo\ibdata1") { Copy-Item -LiteralPath "$viejo\ibdata1" -Destination "$DataDir\ibdata1" -Force }
  Escribir "        Hecho. La carpeta anterior queda en $viejo" 'Green'
  Reponer-Usuarios
}

$ArregloMatarDuplicados = {
  param($d)
  Parar-Mysql
  if (@(Ocupantes-Mysql).Count) { Escribir '        Hay un MySQL que no se deja cerrar: reinicia el equipo y vuelve a pasar 2-REPARAR.bat.' 'Red' }
  else { Escribir '        Parados todos los MySQL de XAMPP.' }
}

# =====================================================================
#  Otros XAMPP en el equipo (en el aula, C: está congelada: el bueno es el de D:)
# =====================================================================

$BasesSistema = @('mysql', 'performance_schema', 'phpmyadmin', 'test', 'information_schema', 'sys')
$WebFabrica = @('dashboard', 'img', 'webalizer', 'xampp', 'forbidden', 'restricted', 'index.php', 'index.html', 'favicon.ico', 'applications.html', 'bitnami.css')

function Bajo([string]$Ruta, [string]$Raiz) { return [bool]($Ruta -and $Raiz -and $Ruta.StartsWith("$($Raiz.TrimEnd('\'))\", [StringComparison]::OrdinalIgnoreCase)) }

function Procesos-De([string]$Raiz) {
  return @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^(httpd|mysqld|xampp-control|php-cgi|php)\.exe$' } | ForEach-Object {
      $r = Ruta-De-Proceso $_
      if (Bajo $r $Raiz) { [pscustomobject]@{ Id = [int]$_.ProcessId; Nombre = $_.Name; Path = $r } }
    })
}

function Servicios-De([string]$Raiz) {
  return @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object { Bajo (Exe-De-Servicio $_.PathName) $Raiz })
}

# Bases de usuario y proyectos de htdocs (sin lo que trae XAMPP de fábrica)
function Datos-De([string]$Raiz) {
  $dd = "$Raiz\mysql\data"
  $bases = @()
  if (Test-Path -LiteralPath $dd) {
    $bases = @(Get-ChildItem -LiteralPath $dd -Directory -ErrorAction SilentlyContinue |
      Where-Object { $BasesSistema -notcontains $_.Name.ToLowerInvariant() } | ForEach-Object { $_.Name })
  }
  $web = @(Get-ChildItem -LiteralPath "$Raiz\htdocs" -Force -ErrorAction SilentlyContinue |
    Where-Object { $WebFabrica -notcontains $_.Name.ToLowerInvariant() } | ForEach-Object { $_.Name })
  return @{ DataDir = $dd; Bases = $bases; Web = $web }
}

# Unidad donde debe ir XAMPP: la primera fija que no sea la del sistema ni la de este pen
function Destino-Migracion {
  $pen = ''
  if ($PSScriptRoot) { $pen = (Split-Path -Qualifier $PSScriptRoot).ToUpperInvariant() }
  $u = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction SilentlyContinue |
    Where-Object { $_.Size -and $_.DeviceID.ToUpperInvariant() -ne $env:SystemDrive.ToUpperInvariant() -and $_.DeviceID.ToUpperInvariant() -ne $pen } |
    Sort-Object DeviceID | Select-Object -First 1)
  if ($u.Count) { return "$($u[0].DeviceID)\xampp" }
  return $null
}

function Parar-Otro([string]$Raiz) {
  foreach ($s in @(Servicios-De $Raiz)) {
    if ($s.State -eq 'Running') { Stop-Service -Name $s.Name -Force -ErrorAction SilentlyContinue }
    Set-Service -Name $s.Name -StartupType Disabled -ErrorAction SilentlyContinue
    Escribir "        servicio $($s.Name) parado y desactivado"
  }
  foreach ($p in @(Procesos-De $Raiz)) {
    if ($p.Nombre -match 'mysqld|mariadbd') { [void](Apagar-Limpio $p.Id) }
    Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
    Escribir "        cerrado $($p.Nombre) de $Raiz"
  }
  Start-Sleep -Seconds 2
  if ($Raiz.Substring(0, 2).ToUpperInvariant() -eq $env:SystemDrive.ToUpperInvariant()) {
    Escribir "        Ojo: si $($env:SystemDrive) está congelado, al reiniciar ese XAMPP vuelve como estaba. Para quitarlo del todo, que lo borre quien gestiona la imagen del aula." 'Yellow'
  }
}

# Copia de seguridad de htdocs y de la carpeta de datos de MySQL (en bruto, con MySQL parado)
function Copia-Migracion([string]$Raiz, [string]$Bk) {
  foreach ($par in @(@("$Raiz\htdocs", "$Bk\htdocs"), @("$Raiz\mysql\data", "$Bk\mysql_data"))) {
    if (-not (Test-Path -LiteralPath $par[0])) { continue }
    $r = Ejecutar 'robocopy.exe' @($par[0], $par[1], '/E', '/R:1', '/W:1', '/NFL', '/NDL', '/NP', '/NJH') -Segundos 3600
    if ($r.Codigo -lt 0 -or $r.Codigo -ge 8) { Escribir "        ERROR en la copia de seguridad de $($par[0]); no sigo: $($r.Salida)" 'Red'; return $false }
  }
  Escribir "        Copia de seguridad hecha: $Bk (htdocs y mysql_data)" 'Cyan'
  return $true
}

# Arranca un mysqld aparte (puerto libre, solo local, sin cargar usuarios) y devuelve @{ Proc; Puerto }
function Mysqld-Aparte([string]$MyRaiz, [string]$Log, [string]$Datos = '') {
  if (-not $Datos) { $Datos = "$MyRaiz\data" }
  $puerto = Puerto-Libre @(3390..3399)
  if (-not $puerto) { return $null }
  $exe = "$MyRaiz\bin\mysqld.exe"
  if (-not (Test-Path -LiteralPath $exe)) { return $null }
  $a = @()
  if (Test-Path -LiteralPath "$MyRaiz\bin\my.ini") { $a += "--defaults-file=`"$MyRaiz\bin\my.ini`"" }
  $a += @("--basedir=`"$MyRaiz`"", "--datadir=`"$Datos`"", "--innodb-data-home-dir=`"$Datos`"", "--innodb-log-group-home-dir=`"$Datos`"",
    # mysqld se cambia a la carpeta de datos al arrancar: las rutas sin unidad de my.ini ("/xampp/tmp")
    # irían a la unidad de los datos (C: si están en TEMP). Se dan completas.
    "--tmpdir=`"$($env:TEMP)`"", "--plugin-dir=`"$MyRaiz\lib\plugin`"",
    "--port=$puerto", '--bind-address=127.0.0.1', '--skip-grant-tables', '--skip-slave-start', "--socket=migracion$puerto", "--log-error=`"$Log`"", '--standalone')
  try { $p = Lanzar-Mysqld $exe $a $MyRaiz }
  catch { return $null }
  if (-not (Esperar-Puerto $puerto $p 40)) {
    if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    return $null
  }
  Start-Sleep -Seconds 2
  return @{ Proc = $p; Puerto = $puerto; Admin = "$MyRaiz\bin\mysqladmin.exe"; Datos = $Datos }
}

function Parar-Aparte($m) {
  if (-not $m) { return }
  if (-not (Apagar-Limpio $m.Proc.Id) -and (Test-Path -LiteralPath $m.Admin)) { [void](Ejecutar $m.Admin @('-u', 'root', '-h', '127.0.0.1', '-P', "$($m.Puerto)", 'shutdown') -Segundos 40) }
  for ($i = 0; $i -lt 20 -and -not $m.Proc.HasExited; $i++) { Start-Sleep -Seconds 1 }
  if (-not $m.Proc.HasExited) { Stop-Process -Id $m.Proc.Id -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Seconds 1
}

# Pasa a este XAMPP las webs y bases del otro, sin pisar nada de lo que ya hay
$ArregloMigrarOtro = {
  param($d)
  $o = $d.Raiz
  Parar-Otro $o
  $bk = "$X\_migracion_$TS\" + (($o -replace '[:\\/]+', '_').Trim('_'))
  Escribir "        Copia de seguridad del XAMPP de $o ..."
  if (-not (Copia-Migracion $o $bk)) { return }
  $dat = Datos-De $o

  # Webs: lo que no existe aquí se copia; lo que existe, solo se le añaden los archivos que le falten
  foreach ($w in $dat.Web) {
    $src = Join-Path "$o\htdocs" $w
    $dst = Join-Path "$X\htdocs" $w
    $esDir = Test-Path -LiteralPath $src -PathType Container
    if (-not (Test-Path -LiteralPath $dst)) {
      if ($esDir) { [void](Ejecutar 'robocopy.exe' @($src, $dst, '/E', '/R:1', '/W:1', '/NFL', '/NDL', '/NP', '/NJH') -Segundos 1800) }
      else { Copy-Item -LiteralPath $src -Destination $dst }
      Escribir "        web ${w}: copiada a $X\htdocs"
    }
    elseif ($esDir) {
      $l = Ejecutar 'robocopy.exe' @($src, $dst, '/L', '/E', '/XL', '/XX', '/NJH', '/NJS', '/NDL', '/FP', '/NS', '/NC', '/R:0', '/W:0') -Segundos 300
      $dist = @($l.Salida -split "`r?`n" | Where-Object { $_.Trim() })
      [void](Ejecutar 'robocopy.exe' @($src, $dst, '/E', '/XC', '/XN', '/XO', '/R:1', '/W:1', '/NFL', '/NDL', '/NP', '/NJH') -Segundos 1800)
      if ($dist.Count) {
        Escribir "        web ${w}: ya existía aquí. Añadidos los archivos que faltaban; $($dist.Count) archivos distintos NO los piso (están en la copia)." 'Yellow'
        Detalle "--- web ${w}: archivos distintos entre $src y $dst ---"
        $dist | ForEach-Object { Detalle $_.Trim() }
      }
      else { Escribir "        web ${w}: ya existía aquí; añadidos los archivos que faltaban" }
    }
    elseif ((Get-FileHash -LiteralPath $src).Hash -ne (Get-FileHash -LiteralPath $dst).Hash) {
      Escribir "        archivo ${w}: distinto del de aquí, NO lo piso (está en la copia)" 'Yellow'
    }
  }

  # Bases: se exportan a .sql desde su MySQL y se importan aquí solo las que no existen
  if (-not $dat.Bases.Count) { return }
  $ya = @($dat.Bases | Where-Object { Test-Path -LiteralPath (Join-Path $DataDir $_) })
  $nuevas = @($dat.Bases | Where-Object { -not (Test-Path -LiteralPath (Join-Path $DataDir $_)) })
  foreach ($b in $ya) { Escribir "        base ${b}: ya existe en $X, NO la piso (está en la copia)" 'Yellow' }
  if (-not $nuevas.Count) { return }
  [void](New-Item -ItemType Directory -Path "$bk\sql" -Force)
  Escribir "        Exportando a .sql: $($nuevas -join ', ') ..."
  $m = Mysqld-Aparte "$o\mysql" "$bk\sql\mysqld-origen.log"
  if (-not $m) { Escribir "        No consigo arrancar el MySQL de $o para exportarlas. Quedan en bruto en $bk\mysql_data." 'Red'; return }
  $dump = "$o\mysql\bin\mysqldump.exe"
  if (-not (Test-Path -LiteralPath $dump)) { $dump = "$MyDir\bin\mysqldump.exe" }
  $ok = @()
  foreach ($b in $nuevas) {
    $f = "$bk\sql\$b.sql"
    $r = Ejecutar $dump @('-u', 'root', '-h', '127.0.0.1', '-P', "$($m.Puerto)", '--single-transaction', '--routines', '--triggers', '--databases', $b, "--result-file=$f") -Segundos 900
    if ($r.Codigo -eq 0 -and (Test-Path -LiteralPath $f)) { $ok += $b }
    else { Escribir "        base ${b}: no se pudo exportar ($($r.Salida))" 'Red' }
  }
  Parar-Aparte $m
  if (-not $ok.Count) { return }

  Parar-Mysql
  $m = Mysqld-Aparte $MyDir "$bk\sql\mysqld-destino.log"
  if (-not $m) { Escribir "        No consigo arrancar el MySQL de $X para importarlas. Están en $bk\sql: vuelve a pasar 2-REPARAR cuando MySQL funcione." 'Red'; return }
  foreach ($b in $ok) {
    $r = Ejecutar $MysqlCli @('-u', 'root', '-h', '127.0.0.1', '-P', "$($m.Puerto)", '-e', ('source ' + ("$bk\sql\$b.sql" -replace '\\', '/'))) -Segundos 1800
    if ($r.Codigo -eq 0) { Escribir "        base ${b}: pasada a $X" 'Green' }
    else { Escribir "        base ${b}: falló al importarla ($($r.Salida)). El .sql está en $bk\sql" 'Red' }
  }
  Parar-Aparte $m
}

# Error 1130: no hay usuario root para este equipo. Se recrea con MySQL arrancado sin permisos
# Con MySQL en marcha en su puerto: ¿puede entrar root? (1045 = tiene contraseña: también vale)
function Login-Sano {
  if (-not (Test-Path -LiteralPath $MysqlCli)) { return $true }
  $r = Ejecutar $MysqlCli @('-u', 'root', '-h', '127.0.0.1', '-P', "$PuertoMy", '--connect-timeout=5', '-e', 'SELECT 1;') -Segundos 20
  if ($r.Codigo -ne 0) { Detalle "--- prueba de entrada como root ---"; Detalle $r.Salida }
  return [bool]($r.Codigo -eq 0 -or $r.Salida -match '1045|Access denied')
}

# Con MySQL parado: ¿hay root para este equipo? 'falta', 'clave' (tiene contraseña), 'sin-clave' o '' (no lo sé)
function Root-Estado {
  $m = Mysqld-Aparte $MyDir (Join-Path $env:TEMP "xampp-doctor-root-$TS.log")
  if (-not $m) { return '' }
  $r = Ejecutar $MysqlCli @('-u', 'root', '-h', '127.0.0.1', '-P', "$($m.Puerto)", '-N', '-e', 'SELECT Host, JSON_VALUE(Priv, ''$.authentication_string'') FROM mysql.global_priv WHERE User = ''root'';') -Segundos 30
  Parar-Aparte $m
  Detalle '--- root en mysql.global_priv (host, contraseña cifrada) ---'
  Detalle (($r.Salida -split "`r?`n" | ForEach-Object { ($_ -split "`t")[0] + $(if (($_ -split "`t").Count -gt 1 -and ($_ -split "`t")[1] -notin @('', 'NULL')) { "`t(con contraseña)" } else { '' }) }) -join "`n")
  if ($r.Codigo -ne 0) { return '' }
  $filas = @($r.Salida -split "`r?`n" | Where-Object { $_ -match "^(localhost|127\.0\.0\.1|::1)`t" })
  if (-not $filas.Count) { return 'falta' }
  if (@($filas | Where-Object { ($_ -split "`t")[1] -notin @('', 'NULL') }).Count) { return 'clave' }
  return 'sin-clave'
}

function Recrear-Root {
  [void](New-Item -ItemType Directory -Path $DirRegistros -Force)
  $m = Mysqld-Aparte $MyDir "$DirRegistros\mysqld-root-$((Get-Date).ToString('HHmmss')).log"
  if (-not $m) { return @{ Ok = $false; Salida = 'No consigo arrancar MySQL aparte (sin cargar usuarios).' } }
  $base = @('-u', 'root', '-h', '127.0.0.1', '-P', "$($m.Puerto)")
  $u = Ejecutar $MysqlCli ($base + @('-e', 'SELECT User, Host FROM mysql.user;')) -Segundos 30
  Detalle '--- usuarios de MySQL ---'
  Detalle $u.Salida
  # ¿Están sanas las tablas de permisos? (si no, el arreglo es repararlas, no tocar usuarios)
  $c = Ejecutar $MysqlCli ($base + @('-e', 'CHECK TABLE mysql.global_priv, mysql.db, mysql.tables_priv, mysql.columns_priv, mysql.procs_priv, mysql.proxies_priv, mysql.roles_mapping;')) -Segundos 120
  Detalle '--- CHECK TABLE de las tablas de permisos ---'
  Detalle $c.Salida
  if ($c.Codigo -ne 0 -or $c.Salida -match '\t(error|Error)\t|corrupt|crashed|wrong checksum|Incorrect file format|doesn''t exist') {
    Parar-Aparte $m
    return @{ Ok = $false; Salida = ('Tablas de permisos dañadas (Aria): ' + (($c.Salida -split "`r?`n" | Where-Object { $_ -match 'error|corrupt|crashed|checksum|Incorrect|exist' } | Select-Object -First 3) -join ' | ')) }
  }
  # Con --skip-grant-tables se escribe directamente en la tabla (sin FLUSH PRIVILEGES); solo se
  # añade lo que falta: si root ya existe, no se toca
  # password_last_changed = ahora (con 0, MariaDB la da por caducada: ERROR 1820 «You must SET PASSWORD»)
  $priv = 'CONCAT(''{"access":18446744073709551615,"plugin":"mysql_native_password","authentication_string":"","password_last_changed":'', UNIX_TIMESTAMP(), ''}'')'
  $sql = ''
  foreach ($h in @('localhost', '127.0.0.1', '::1')) {
    $sql += "INSERT IGNORE INTO mysql.global_priv (Host, User, Priv) VALUES ('$h', 'root', $priv); "
  }
  # root que ya existía pero con la contraseña caducada (password_last_changed 0 o password_expired)
  $sql += 'UPDATE mysql.global_priv SET Priv = JSON_REMOVE(JSON_SET(Priv, ''$.password_last_changed'', UNIX_TIMESTAMP()), ''$.password_expired'') WHERE User = ''root'' AND (JSON_VALUE(Priv, ''$.password_last_changed'') = ''0'' OR JSON_VALUE(Priv, ''$.password_expired'') = ''true''); '

  $sql += "INSERT IGNORE INTO mysql.proxies_priv (Host, User, Proxied_host, Proxied_user, With_grant, Grantor) VALUES ('localhost', 'root', '', '', 1, '');"
  $r = Ejecutar $MysqlCli ($base + @('-e', $sql)) -Segundos 60
  Parar-Aparte $m
  return @{ Ok = ($r.Codigo -eq 0); Salida = $r.Salida }
}

# Error 1130: MySQL no reconoce a root desde este equipo. Puede faltar root o estar dañada la tabla
# de permisos (entonces MySQL no lee a nadie): se recrea root y, si la tabla está rota, se repara antes
$ArregloRoot = {
  param($d)
  if (-not (Preparar-Datos)) { return }
  $r = Recrear-Root
  if (-not $r.Ok -and $r.Salida -match 'Aria|checksum|1030|crashed|Incorrect file format|error 176|marked as|dañadas') {
    Escribir "        La tabla de permisos está dañada ($(($r.Salida -split "`r?`n")[0].Trim())). Paso a repararla:" 'Yellow'
    & $ArregloSistema $d
    Parar-Mysql
    $r = Recrear-Root
    if (-not $r.Ok -and $r.Salida -match 'dañadas') {
      Escribir '        Siguen dañadas tras repararlas: las repongo de fábrica.' 'Yellow'
      & $ArregloSistema @{ Forzar = $true }
      Parar-Mysql
      $r = Recrear-Root
    }
  }
  if ($r.Ok) { Escribir '        root vuelve a poder entrar desde este equipo (sin contraseña, como viene XAMPP).' 'Green' }
  else { Escribir "        No se pudo: $($r.Salida)" 'Red' }
}

$ArregloPararOtro = {
  param($d)
  Parar-Otro $d.Raiz
}

# XAMPP solo en la unidad del sistema (congelada): copiarlo entero a D: y ajustar sus rutas
$ArregloMoverAD = {
  param($d)
  $dest = $d.Destino
  if (-not $dest) { Escribir '        No hay otra unidad fija (D:) donde ponerlo.' 'Red'; return }
  if (Test-Path -LiteralPath $dest) { Escribir "        Ya existe $dest y no es un XAMPP completo: no lo piso. Renómbralo y repite." 'Red'; return }
  Escribir "        Copio $X entero a $dest. El de $X no se borra."
  if (-not (Confirmar "¿Pasar XAMPP a $dest?")) { Escribir '        Saltado.'; return }
  $viejo = $X
  Parar-Apache
  Parar-Mysql
  Parar-Otro $viejo
  if (-not (Copia-Migracion $viejo "$($dest.Substring(0, 2))\xampp_migracion_$TS")) { return }
  Escribir "        Copiando $viejo a $dest (puede tardar unos minutos)..."
  $r = Ejecutar 'robocopy.exe' @($viejo, $dest, '/E', '/R:1', '/W:1', '/NFL', '/NDL', '/NP', '/NJH', '/XD', "$viejo\_copias_reparacion") -Segundos 3600
  if ($r.Codigo -lt 0 -or $r.Codigo -ge 8) { Escribir "        Falló la copia: $($r.Salida)" 'Red'; return }
  Fijar-Rutas $dest
  $script:OtrosXampp = @($OtrosXampp) + $viejo
  & $ArregloReubicar @{ Viejo = $viejo }
  Escribir "        Hecho. A partir de ahora abre $dest\xampp-control.exe (el de $viejo no lo uses)." 'Green'
}

# =====================================================================
#  Deshacer una reparación (con las copias de <xampp>\_copias_reparacion\<fecha>)
# =====================================================================

# Archivos de una copia que se pueden devolver (no los registros de la herramienta)
function Archivos-Copia([string]$Dir) {
  return @(Get-ChildItem -LiteralPath $Dir -Recurse -File -ErrorAction SilentlyContinue | Where-Object {
      $rel = $_.FullName.Substring($Dir.Length + 1)
      $rel -notmatch '^_registros\\' -and $rel -ne 'permisos-originales.acl' })
}

# A qué archivo corresponde una copia: "apache\conf\httpd.conf" -> <xampp>\apache\conf\httpd.conf.
# De fuera de XAMPP solo se devuelve el hosts de Windows ("C\Windows\...\hosts"), que es lo único que se cambia allí.
# En _copias_reparacion puede escribir cualquiera que use el PC y esto se ejecuta como administrador: sin este
# límite, bastaría con dejar ahí una carpeta "C\Windows\..." para cambiar archivos del sistema.
function Destino-De-Copia([string]$Rel) {
  if ($Rel -notmatch '^[A-Za-z]\\') { return (Join-Path $X $Rel) }
  $hosts = "$env:windir\System32\drivers\etc\hosts"
  if ($Rel -ieq ($hosts -replace ':', '')) { return $hosts }
  return $null
}

function Deshacer {
  Seccion 'DESHACER UNA REPARACIÓN'
  $raiz = "$X\_copias_reparacion"
  $dirs = @(Get-ChildItem -LiteralPath $raiz -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -ne $TS -and @(Archivos-Copia $_.FullName).Count } |
    Sort-Object Name -Descending)
  if (-not $dirs.Count) { Escribir "  No hay copias de reparaciones anteriores en $raiz." 'Yellow'; return }
  Escribir '  Reparaciones que se pueden deshacer (la más reciente primero):'
  for ($i = 0; $i -lt $dirs.Count; $i++) {
    $n = $dirs[$i].Name
    $fecha = $n
    if ($n -match '^(\d{4})(\d{2})(\d{2})-(\d{2})(\d{2})(\d{2})$') { $fecha = "$($Matches[3])/$($Matches[2])/$($Matches[1]) $($Matches[4]):$($Matches[5])" }
    $c = @(Archivos-Copia $dirs[$i].FullName).Count
    Escribir ("    {0}) {1}  ({2} archivos)" -f ($i + 1), $fecha, $c)
  }
  $sel = $dirs[0]
  if ($Copia) {
    $sel = @($dirs | Where-Object { $_.Name -eq $Copia })[0]
    if (-not $sel) { Escribir "  No existe la copia $Copia." 'Red'; return }
  }
  else {
    $r = Read-Host '  Número de la reparación que quieres deshacer (Intro = 1, la última)'
    if ($r -match '^\d+$' -and [int]$r -ge 1 -and [int]$r -le $dirs.Count) { $sel = $dirs[[int]$r - 1] }
  }
  $lista = @()
  foreach ($f in @(Archivos-Copia $sel.FullName)) {
    $rel = $f.FullName.Substring($sel.FullName.Length + 1)
    $dest = Destino-De-Copia $rel
    if (-not $dest) { Escribir "  No se devuelve, porque está fuera de XAMPP: $rel" 'Yellow'; continue }
    $lista += [pscustomobject]@{ Copia = $f.FullName; Destino = $dest }
  }
  Escribir ''
  Escribir "  Vuelven a como estaban antes de la reparación $($sel.Name):"
  foreach ($l in $lista) { Escribir "    $($l.Destino)" }
  if (-not (Confirmar '¿Devolverlos a como estaban?' -Preguntar)) { Escribir '  No he cambiado nada.'; return }
  $svc = @(Servicios-De $X | Where-Object { $_.State -eq 'Running' } | ForEach-Object { $_.Name })
  Parar-Apache
  Parar-Mysql
  foreach ($l in $lista) {
    Respaldar $l.Destino
    $d = Get-Item -LiteralPath $l.Destino -ErrorAction SilentlyContinue
    if ($d -and $d.IsReadOnly) { $d.IsReadOnly = $false }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $l.Destino) | Out-Null
    Copy-Item -LiteralPath $l.Copia -Destination $l.Destino -Force
    Escribir "    devuelto: $($l.Destino)" 'Green'
  }
  foreach ($s in $svc) { Start-Service -Name $s -ErrorAction SilentlyContinue; Escribir "    servicio $s arrancado otra vez" }
  Escribir ''
  Escribir "  Hecho. Cómo estaban justo antes de deshacer queda en $DirCopias (por si quieres volver)." 'Cyan'
  Escribir '  Ahora pasa 2-REPARAR.bat para que revise lo demás.' 'Cyan'
}

function Revisar-OtrosXampp {
  $sis = $env:SystemDrive.ToUpperInvariant()
  if ($X.Substring(0, 2).ToUpperInvariant() -eq $sis) {
    $dest = Destino-Migracion
    $exp = "En el aula $sis está congelada: lo que se guarde ahí (webs, bases) se pierde al reiniciar, y apagar con MySQL abierto lo estropea."
    if ($dest) {
      Hallazgo 'xampp-en-sistema' ERROR "XAMPP está en $sis, la unidad del sistema" "$exp`nDebe estar en $dest." -Arreglo $ArregloMoverAD -Datos @{ Destino = $dest; Exclusivo = $true } -QueHace "copia de seguridad de htdocs y bases, y pasarlo entero a $dest ajustando sus rutas" -Arriesgado
    }
    else { Hallazgo 'xampp-en-sistema' INFO "XAMPP está en $sis, la unidad del sistema" "No hay otra unidad fija, así que está bien ahí. Solo si $sis está congelada (pasa en aulas) se pierde lo guardado al reiniciar." }
  }
  foreach ($o in $OtrosXampp) {
    $proc = @(Procesos-De $o)
    $svc = @(Servicios-De $o)
    $dat = Datos-De $o
    $exp = @()
    if ($proc.Count) { $exp += 'En marcha: ' + (($proc | ForEach-Object { "$($_.Nombre) (PID $($_.Id))" }) -join ', ') }
    if ($svc.Count) { $exp += 'Servicios: ' + (($svc | ForEach-Object { "$($_.Name) ($($_.State), $($_.StartMode))" }) -join ', ') }
    if ($dat.Bases.Count) { $exp += 'Bases de datos propias: ' + ($dat.Bases -join ', ') }
    if ($dat.Web.Count) {
      $w = 'En htdocs: ' + (($dat.Web | Select-Object -First 12) -join ', ')
      if ($dat.Web.Count -gt 12) { $w += " y $($dat.Web.Count - 12) más" }
      $exp += $w
    }
    if ($o.Substring(0, 2).ToUpperInvariant() -eq $sis) { $exp += "Está en $sis (congelada en el aula): lo que se guarda ahí se pierde al reiniciar." }
    $id = 'otro-' + ($o -replace '[^A-Za-z0-9]', '')
    if ($proc.Count -or $svc.Count) {
      Hallazgo "$id-marcha" ERROR "Hay otro XAMPP en $o y está en marcha (se pelea por los puertos con este)" ($exp -join "`n") -Arreglo $ArregloPararOtro -Datos @{ Raiz = $o } -QueHace 'pararlo y desactivar sus servicios'
    }
    # ¿Queda algo por pasar? (bases que aquí no existen, webs que no están o a las que les faltan archivos)
    $faltan = @()
    foreach ($b in $dat.Bases) { if (-not (Test-Path -LiteralPath (Join-Path $DataDir $b))) { $faltan += "base $b" } }
    foreach ($w in $dat.Web) {
      $src = Join-Path "$o\htdocs" $w; $dst = Join-Path "$X\htdocs" $w
      if (-not (Test-Path -LiteralPath $dst)) { $faltan += "web $w" }
      elseif (Test-Path -LiteralPath $src -PathType Container) {
        $l = Ejecutar 'robocopy.exe' @($src, $dst, '/L', '/E', '/XC', '/XN', '/XO', '/XX', '/NJH', '/NJS', '/NDL', '/FP', '/NS', '/NC', '/R:0', '/W:0') -Segundos 120
        if (@($l.Salida -split "`r?`n" | Where-Object { $_.Trim() }).Count) { $faltan += "web $w (archivos nuevos)" }
      }
    }
    if (($dat.Bases.Count -or $dat.Web.Count) -and -not $faltan.Count) {
      Hallazgo "$id-datos" INFO "El otro XAMPP ($o) tiene webs o bases propias, pero ya están todas en $X" (($exp -join "`n") + "`nLas que tienen el mismo nombre no se pisaron: la versión de $o está en $X\_migracion_<fecha> si se pasó antes.")
    }
    elseif ($dat.Bases.Count -or $dat.Web.Count) {
      $exp += 'Falta pasar: ' + ($faltan -join ', ')
      Hallazgo "$id-datos" AVISO "El otro XAMPP ($o) tiene webs o bases de datos propias" (($exp -join "`n") + "`nSe pueden pasar a $X sin pisar nada de lo que ya hay.") -Arreglo $ArregloMigrarOtro -Datos @{ Raiz = $o; Ultimo = $true } -QueHace "copia de seguridad de su htdocs y sus bases en $X\_migracion_<fecha>, y pasar aquí lo que no exista"
    }
    elseif (-not ($proc.Count -or $svc.Count)) { Hallazgo $id INFO "Hay otro XAMPP en $o (parado, sin webs ni bases propias)" ($exp -join "`n") }
  }
}

$ArregloPhpIni = {
  param($d)
  $origen = @("$PhpDir\php.ini-development", "$PhpDir\php.ini-production") | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
  if (-not $origen) { Escribir '        No hay php.ini-development: hay que reinstalar PHP.' 'Red'; return }
  $t = [IO.File]::ReadAllText($origen, $Latin1)
  $t = [regex]::Replace($t, '(?im)^\s*;?\s*extension_dir\s*=\s*"ext"\s*$', ('extension_dir="' + $PhpDir + '\ext"'))
  foreach ($e in 'mysqli', 'pdo_mysql', 'mbstring', 'openssl', 'curl', 'fileinfo', 'gd', 'zip') {
    $t = [regex]::Replace($t, "(?im)^\s*;\s*(extension\s*=\s*$e)\s*$", '$1')
  }
  [IO.File]::WriteAllText($PhpIni, $t, $Latin1)
  Escribir "        Creado $PhpIni a partir de $(Split-Path -Leaf $origen)." 'Green'
}

$ArregloExtDir = {
  param($d)
  $t = Leer $PhpIni
  $n = [regex]::Replace($t, '(?im)^[ \t]*extension_dir[ \t]*=[^\r\n]*', ('extension_dir="' + $PhpDir + '\ext"'))
  if ($n -ne $t) { Guardar $PhpIni $n }
}

# Extensiones de php.ini que PHP no puede cargar (la DLL no está o es de otra versión de PHP, p. ej.
# copiada de un tutorial): se desactivan con «;» (con copia). Las imprescindibles nunca: si fallan
# ellas, la causa es otra (extension_dir, Visual C++).
$ArregloExtRotas = {
  param($d)
  $t = Leer $PhpIni
  $n = $t
  foreach ($e in $d.Ext) {
    $rx = '(?im)^([ \t]*(?:zend_)?extension[ \t]*=[ \t]*"?(?:[^"\r\n;]*[\\/])?(?:php_)?' + [regex]::Escape($e) + '(?:\.dll)?"?)[ \t]*(?=\r?$)'
    $n = [regex]::Replace($n, $rx, ';$1   ; desactivada por 2-REPARAR: PHP no la puede cargar')
  }
  if ($n -ne $t) { Guardar $PhpIni $n; Escribir "        Desactivadas en php.ini: $($d.Ext -join ', ')" }
  else { Escribir '        No encuentro esas líneas en php.ini.' 'Yellow' }
}

$ArregloExtensiones = {
  param($d)
  $t = Leer $PhpIni
  $n = $t
  foreach ($e in $d.Faltan) {
    $rx = "(?im)^[ \t]*;[ \t]*(extension[ \t]*=[ \t]*(?:php_)?$e(?:\.dll)?)[ \t]*(?=\r?$)"
    # Si ya está activa no se toca (falla por otra cosa, p. ej. extension_dir). Si está comentada varias
    # veces, como en el php.ini de XAMPP, se activa solo la primera: dos veces da «already loaded».
    if ([regex]::IsMatch($n, "(?im)^\s*extension\s*=\s*(?:php_)?$e(?:\.dll)?\s*$")) { continue }
    if ([regex]::IsMatch($n, $rx)) { $n = ([regex]$rx).Replace($n, '$1', 1) }
    else {
      $n = [regex]::Replace($n, '(?im)^(\s*\[PHP\]\s*)$', "`$1`r`nextension=$e")
    }
  }
  if ($n -ne $t) { Guardar $PhpIni $n }
}

# Extensiones puestas dos veces en php.ini («Module "x" is already loaded»): se queda la primera
$ArregloExtDobles = {
  param($d)
  $t = Leer $PhpIni
  $n = $t
  foreach ($e in $d.Ext) {
    $rx = '(?im)^([ \t]*extension[ \t]*=[ \t]*"?(?:php_)?' + [regex]::Escape($e) + '(?:\.dll)?"?[ \t]*)(?=\r?$)'
    $primera = [regex]::Match($n, $rx)
    if ($primera.Success) { $n = ([regex]$rx).Replace($n, ';$1', -1, $primera.Index + $primera.Length) }
  }
  if ($n -ne $t) { Guardar $PhpIni $n; Escribir "        Quitadas las repetidas: $($d.Ext -join ', ')" }
  else { Escribir '        No encuentro las repetidas en php.ini.' 'Yellow' }
}

# Error de sintaxis en la configuración de Apache (lo típico: un host virtual mal escrito). Se desactiva
# (comenta) solo la línea o el bloque <...> que señala «httpd -t», con copia, y se repite hasta que la
# configuración sea correcta. Nunca las líneas de base de XAMPP (ServerRoot, SRVROOT, LoadModule):
# esas fallan por otra causa (XAMPP movido, Visual C++) y comentarlas lo empeoraría.
$ArregloConfApache = {
  param($d)
  $vistas = @{}
  for ($vuelta = 1; $vuelta -le 15; $vuelta++) {
    $t = Ejecutar $Httpd @('-t') -Dir "$ApDir\bin"
    if ($t.Salida -match 'Syntax OK') { Escribir '        La configuración de Apache ya es correcta (httpd -t).' 'Green'; return }
    # Con Include, el error viene anidado («line 521 of httpd.conf: ... line 47 of httpd-vhosts.conf: ...»):
    # el de verdad es el último. La ruta lleva letra de unidad (D:/...), así que no vale cortar en «:».
    $ms = [regex]::Matches($t.Salida, 'Syntax error on line (\d+) of ((?:[A-Za-z]:)?[^:\r\n]+):')
    $m = $null
    if ($ms.Count) { $m = $ms[$ms.Count - 1] }
    if (-not $m) { Escribir "        Apache dice algo que no sé arreglar solo:`n          $(($t.Salida -split "`r?`n" | Select-Object -First 3) -join "`n          ")" 'Red'; return }
    $n = [int]$m.Groups[1].Value
    $f = $m.Groups[2].Value.Trim() -replace '/', '\'
    $motivo = (($t.Salida.Substring($m.Index + $m.Length) -split "`r?`n") | Where-Object { $_.Trim() } | Select-Object -First 1)
    $motivo = ([string]$motivo).Trim() -replace '^(?:[A-Za-z]:)?[^:\r\n]+:\d+:\s*', ''
    if (-not (Bajo $f $X) -or -not (Test-Path -LiteralPath $f)) { Escribir "        El error está en $f, fuera de XAMPP: no lo toco." 'Red'; return }
    if ($vistas["$f|$n"]) { Escribir "        La línea $n de $f sigue dando error: no sigo." 'Red'; return }
    $vistas["$f|$n"] = $true
    $lineas = [Collections.Generic.List[string]]@((Leer $f) -split "`r?`n")
    if ($n -lt 1 -or $n -gt $lineas.Count) { Escribir "        No encuentro la línea $n en $f." 'Red'; return }
    $txt = $lineas[$n - 1].Trim()
    if ($txt -match '^(ServerRoot|Define\s+SRVROOT|LoadModule)\b') {
      Escribir "        El error está en una línea básica de XAMPP ($txt): no la toco." 'Red'
      Escribir "        Apache dice: $motivo"
      return
    }
    # Qué se desactiva: la línea, o el bloque entero si es la apertura de un <Bloque ...>
    $desde = $n - 1; $hasta = $n - 1
    if ($motivo -match '^<([A-Za-z]+)> was not closed') {
      # Bloque sin cerrar: desde su apertura (la última sin su cierre) hasta el final del archivo
      $nombre = $Matches[1]; $prof = 0
      for ($i = $n - 1; $i -ge 0; $i--) {
        $l = $lineas[$i].Trim()
        if ($l -match "^</$nombre\s*>") { $prof++ }
        elseif ($l -match "^<$nombre[\s>]") { if ($prof -eq 0) { $desde = $i; break }; $prof-- }
      }
      $hasta = $lineas.Count - 1
      $txt = $lineas[$desde].Trim()
    }
    elseif ($txt -match '^<([A-Za-z]+)[\s>]') {
      $nombre = $Matches[1]; $nivel = 0; $hasta = $lineas.Count - 1
      for ($i = $desde; $i -lt $lineas.Count; $i++) {
        $l = $lineas[$i].Trim()
        if ($l -match "^<$nombre[\s>]") { $nivel++ }
        elseif ($l -match "^</$nombre\s*>") { $nivel--; if ($nivel -eq 0) { $hasta = $i; break } }
      }
    }
    Respaldar $f
    for ($i = $desde; $i -le $hasta; $i++) {
      if ($lineas[$i].Trim() -and $lineas[$i].TrimStart() -notmatch '^#') { $lineas[$i] = '# [desactivada por 2-REPARAR] ' + $lineas[$i] }
    }
    Guardar $f (($lineas -join "`r`n"))
    $donde = if ($hasta -gt $desde) { "líneas $($desde + 1)-$($hasta + 1)" } else { "línea $n" }
    Escribir "        Apache dice: $motivo"
    Escribir "        Desactivada ($donde de $(Split-Path -Leaf $f)): $txt" 'Yellow'
  }
  Escribir '        Demasiados errores seguidos en la configuración de Apache: trae el informe.' 'Red'
}

$ArregloPidViejo = {
  param($d)
  Remove-Item -LiteralPath $d.Ruta -Force -ErrorAction SilentlyContinue
  Escribir "        borrado $($d.Ruta)"
}

$ArregloPmaClaveVacia = {
  param($d)
  Pma-Poner 'password' ''
  Escribir '        phpMyAdmin entra ahora como root sin contraseña (como MySQL).'
}

$ArregloPmaCookie = {
  param($d)
  Pma-Poner 'auth_type' 'cookie'
  Escribir '        phpMyAdmin pedirá usuario y contraseña al entrar.'
}

$ArregloHosts = {
  param($d)
  $h = "$env:windir\System32\drivers\etc\hosts"
  $t = Leer $h
  $n = [regex]::Replace($t, '(?im)^(\s*(?!127\.0\.0\.1|::1)[0-9a-f.:]+\s+.*\blocalhost\b.*)$', '#$1')
  if ($n -ne $t) { Guardar $h $n }
}

# =====================================================================
#  Comprobaciones
# =====================================================================

function Cargar-Config {
  $script:hc = Leer $HttpdConf
  $script:sslTxt = Leer $SslConf
  $script:SslActivo = [bool]($hc -and $hc -match '(?im)^\s*Include\s+"?conf/extra/httpd-ssl\.conf')
  $script:PuertoApache = 80
  $l = @(Puertos-Listen $hc)
  if ($l.Count) { $script:PuertoApache = $l[0] }
  $script:PuertoSsl = $null
  if ($SslActivo) { $l = @(Puertos-Listen $sslTxt); if ($l.Count) { $script:PuertoSsl = $l[0] } }
  $script:mi = Leer $MyIni
  $script:PuertoMy = 3306
  $v = Ini-Valor $mi 'mysqld' 'port'
  if ($v -match '^\d+$') { $script:PuertoMy = [int]$v }
  $script:DataDir = "$MyDir\data"
  $v = Ini-Valor $mi 'mysqld' 'datadir'
  if ($v) { $script:DataDir = Ruta-Abs $v $MyDir }
  $script:LogErr = Join-Path $DataDir 'mysql_error.log'
  $v = Ini-Valor $mi 'mysqld' 'log_error'
  if ($v) { $script:LogErr = Ruta-Abs $v $DataDir }
  elseif (-not (Test-Path -LiteralPath $LogErr) -and (Test-Path -LiteralPath (Join-Path $DataDir "$env:COMPUTERNAME.err"))) {
    $script:LogErr = Join-Path $DataDir "$env:COMPUTERNAME.err"
  }
  $script:pmaTxt = Leer $PmaConf
  $script:ApacheArriba = $false; $script:ApacheDePrueba = $false
  $script:MysqlArriba = $false; $script:MysqlDePrueba = $false; $script:SalidaConsola = $null
  $script:RootSinClave = $null
}

function Revisar-Sistema {
  Seccion '1. Equipo y carpeta de XAMPP'
  $os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
  $adm = 'no'
  if ($EsAdmin) { $adm = 'sí' }
  Escribir "  Windows: $($os.Caption) ($($os.Version))   Usuario: $env:USERNAME   Administrador: $adm"
  Escribir "  XAMPP en: $X"
  $prop = Leer $PropIni
  if ($prop) { Escribir "  Versión de XAMPP: $(Ini-Valor $prop 'General' 'base_stack_version')" }

  $drv = Get-PSDrive -Name $X.Substring(0, 1) -ErrorAction SilentlyContinue
  if ($drv -and $null -ne $drv.Free) {
    $gb = [math]::Round($drv.Free / 1GB, 1)
    if ($gb -lt 1) { Hallazgo 'disco' ERROR "Casi no queda espacio en $($X.Substring(0,2)) ($gb GB libres)" 'MySQL y Apache fallan sin espacio. Hay que liberar disco (esto no lo arreglo yo).' }
    elseif ($gb -lt 5) { Hallazgo 'disco' AVISO "Poco espacio libre en $($X.Substring(0,2)) ($gb GB)" }
    else { Hallazgo 'disco' OK "Espacio libre en $($X.Substring(0,2)): $gb GB" }
  }
  if ($X -match '\\Program Files') { Hallazgo 'progfiles' AVISO 'XAMPP está dentro de "Program Files"' 'Windows protege esa carpeta y XAMPP da problemas de permisos. Lo recomendable es D:\xampp (en el aula, C: está congelada).' }
  if ($X -match '\s') { Hallazgo 'espacios' AVISO 'La ruta de XAMPP tiene espacios' 'Algunas partes de XAMPP fallan con espacios en la ruta. Lo recomendable es D:\xampp (en el aula, C: está congelada).' }

  # ¿Se ha movido la carpeta sin reubicarla?
  $orig = Ini-Valor $prop 'General' 'installdir'
  $srv = $null
  if ($hc -and $hc -match '(?im)^\s*Define\s+SRVROOT\s+"?([^"\r\n]+)"?') { $srv = ($Matches[1].Trim() -replace '[\\/]apache$', '') }
  $viejo = $null
  if ($orig -and -not (Misma-Ruta $orig $X)) { $viejo = $orig }
  elseif ($srv -and -not (Misma-Ruta $srv $X)) { $viejo = $srv }
  if ($viejo) {
    if ($viejo -match '^[A-Za-z]:') {
      Hallazgo 'movido' ERROR "XAMPP se instaló en $viejo pero ahora está en $X" 'Las configuraciones siguen apuntando a la ruta antigua, así que Apache, PHP y MySQL no encuentran sus archivos.' -Arreglo $ArregloReubicar -Datos @{ Viejo = $viejo; Exclusivo = $true } -QueHace "cambiar $viejo por $X en las configuraciones"
    }
    else { Hallazgo 'movido' INFO "Las rutas de la configuración no llevan letra de unidad ($viejo): XAMPP portable" }
  }
  else { Hallazgo 'movido' OK 'Las rutas de la configuración coinciden con la carpeta de XAMPP' }

  # Permisos de los usuarios normales
  $puede = $false
  try {
    $acl = Get-Acl -LiteralPath $X
    foreach ($r in $acl.Access) {
      try { $sid = $r.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } catch { continue }
      $mod = [Security.AccessControl.FileSystemRights]::Modify
      if (@('S-1-5-32-545', 'S-1-5-11', 'S-1-1-0') -contains $sid -and $r.AccessControlType -eq 'Allow' -and (($r.FileSystemRights -band $mod) -eq $mod)) { $puede = $true }
    }
    if ($puede) { Hallazgo 'permisos' OK 'Los usuarios del equipo pueden escribir en la carpeta de XAMPP' }
    else { Hallazgo 'permisos' AVISO 'Los usuarios normales no pueden escribir en la carpeta de XAMPP' 'Si el panel se abre sin "Ejecutar como administrador", MySQL y Apache no podrán guardar nada y fallarán.' -Arreglo $ArregloPermisos -QueHace 'dar permiso de modificar al grupo Usuarios (se guardan los permisos de antes)' }
  }
  catch { Detalle "No pude leer los permisos de $X : $($_.Exception.Message)" }

  # Archivos de solo lectura
  $ro = @()
  foreach ($f in @($HttpdConf, $SslConf, $PhpIni, $MyIni, $PmaConf, $CtrlIni)) {
    $i = Get-Item -LiteralPath $f -ErrorAction SilentlyContinue
    if ($i -and $i.IsReadOnly) { $ro += $f }
  }
  if (Test-Path -LiteralPath $DataDir) {
    $ro += @(Get-ChildItem -LiteralPath $DataDir -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.IsReadOnly } | ForEach-Object { $_.FullName })
  }
  if ($ro.Count) {
    $lista = ($ro | Select-Object -First 8) -join "`n"
    if ($ro.Count -gt 8) { $lista += "`n... y $($ro.Count - 8) más" }
    Hallazgo 'sololectura' ERROR "Hay $($ro.Count) archivos de XAMPP marcados como solo lectura" $lista -Arreglo $ArregloSoloLectura -Datos @{ Archivos = $ro } -QueHace 'quitarles el "solo lectura"'
  }
  Revisar-OtrosXampp
}

function Revisar-Dependencias {
  Seccion '2. Visual C++ (lo necesitan Apache y PHP)'
  $vc = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64' -ErrorAction SilentlyContinue
  if (-not $vc) { $vc = Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\VisualStudio\14.0\VC\Runtimes\x64' -ErrorAction SilentlyContinue }
  $faltan = @('vcruntime140.dll', 'vcruntime140_1.dll', 'msvcp140.dll' | Where-Object { -not (Test-Path -LiteralPath "$env:windir\System32\$_") })
  if (-not $vc -or $vc.Installed -ne 1 -or $faltan.Count) {
    $exp = 'Sin él, Apache y PHP no arrancan (error de DLL que falta).'
    if ($faltan.Count) { $exp += "`nFaltan: $($faltan -join ', ')" }
    Hallazgo 'vcredist' ERROR 'Falta Visual C++ 2015-2022 (x64)' $exp -Arreglo $ArregloVc -QueHace 'descargarlo de Microsoft e instalarlo' -Arriesgado
  }
  elseif ([int]$vc.Minor -lt 30) {
    Hallazgo 'vcredist' AVISO "Visual C++ está algo viejo (v$($vc.Major).$($vc.Minor))" 'Las versiones nuevas de XAMPP piden la 14.30 o más.' -Arreglo $ArregloVc -QueHace 'actualizarlo desde Microsoft' -Arriesgado
  }
  else { Hallazgo 'vcredist' OK "Visual C++ instalado (v$($vc.Major).$($vc.Minor).$($vc.Bld))" }
}

function Revisar-Puerto([int]$Puerto, [string]$Quien, [string]$Id, [scriptblock]$Arreglo, [hashtable]$Datos, [string]$QueHace) {
  $q = @(Quien-Escucha $Puerto)
  $ajenos = @($q | Where-Object { -not $_.EsXampp })
  $raizOtro = $null
  foreach ($a in $ajenos) { foreach ($o in $OtrosXampp) { if (Bajo $a.Ruta $o) { $raizOtro = $o } } }
  if ($raizOtro) {
    Hallazgo $Id ERROR "El puerto $Puerto, que necesita $Quien, lo tiene el otro XAMPP de $raizOtro" (Describir-Ocupantes $ajenos) -Arreglo $ArregloPararOtro -Datos @{ Raiz = $raizOtro } -QueHace 'parar ese otro XAMPP (los puertos de este no los cambio)'
  }
  elseif (@($ajenos | Where-Object { -not $_.Ruta -and $_.Nombre -match '^(httpd|mysqld|mariadbd)\.exe$' }).Count) {
    Hallazgo $Id ERROR "El puerto $Puerto lo tiene un $(@($ajenos)[0].Nombre) del que Windows no me deja ver la ruta" ((Describir-Ocupantes $ajenos) + "`nPuede ser este mismo XAMPP instalado como servicio, así que NO cambio puertos. Mira en services.msc de qué carpeta es.")
  }
  elseif ($ajenos.Count) {
    Hallazgo $Id ERROR "El puerto $Puerto, que necesita $Quien, lo usa otro programa" (Describir-Ocupantes $ajenos) -Arreglo $Arreglo -Datos $Datos -QueHace $QueHace
  }
  elseif ($q.Count) {
    Hallazgo $Id OK "Puerto $Puerto en uso por el propio XAMPP ($Quien ya está en marcha)"
    Detalle "--- quién escucha en el $Puerto ---"
    Detalle (Describir-Ocupantes $q)
  }
  else { Hallazgo $Id OK "Puerto $Puerto libre para $Quien" }
}

function Revisar-Apache {
  Seccion '3. Apache'
  if (-not (Test-Path -LiteralPath $Httpd)) { Hallazgo 'httpd' ERROR 'Falta apache\bin\httpd.exe' 'Apache está incompleto: hay que reinstalar XAMPP.'; return }
  $v = Ejecutar $Httpd @('-v') -Dir "$ApDir\bin"
  if ($v.Salida) { Escribir "  $(($v.Salida -split "`n")[0])" }
  $t = Ejecutar $Httpd @('-t') -Dir "$ApDir\bin"
  if ($CodigosDll -contains $t.Codigo) {
    Hallazgo 'httpd-dll' ERROR 'Apache no puede ni ejecutarse: le falta una DLL' 'Casi siempre es Visual C++ (mira el apartado 2).'
  }
  elseif ($t.Salida -match 'Syntax OK') { Hallazgo 'httpd-conf' OK 'La configuración de Apache es correcta (httpd -t)' }
  else {
    Hallazgo 'httpd-conf' ERROR 'Error en la configuración de Apache: no arranca' ("Apache dice:`n" + $t.Salida) -Arreglo $ArregloConfApache -QueHace 'desactivar (poner como comentario) la línea o el bloque con el error; queda copia y se puede deshacer'
  }
  Detalle '--- httpd.conf: líneas clave ---'
  if ($hc) { [regex]::Matches($hc, '(?im)^\s*(Define SRVROOT|ServerRoot|Listen|ServerName|DocumentRoot|LoadModule php|PHPIniDir|Include conf/extra/httpd-(ssl|xampp|vhosts)).*$') | ForEach-Object { Detalle $_.Value.Trim() } }

  # Puertos
  $archivos = @($HttpdConf, $SslConf, "$ApDir\conf\extra\httpd-vhosts.conf")
  Revisar-Puerto $PuertoApache 'Apache' 'puerto-apache' $ArregloPuertoApache @{ Puerto = $PuertoApache; Candidatos = @(8080, 8081, 8000, 8888, 8008); Archivos = $archivos; ClaveCtrl = 'Apache' } 'cambiar Apache a otro puerto libre (8080...)'
  if ($PuertoSsl) {
    Revisar-Puerto $PuertoSsl 'Apache (HTTPS)' 'puerto-ssl' $ArregloPuertoApache @{ Puerto = $PuertoSsl; Candidatos = @(4433, 8443, 4443, 9443); Archivos = $archivos; ClaveCtrl = 'ApacheSSL' } 'cambiar HTTPS a otro puerto libre (4433...)'
  }

  # DocumentRoot
  if ($hc -and $hc -match '(?im)^\s*DocumentRoot\s+"?([^"\r\n]+)"?') {
    $dr = Ruta-Abs ($Matches[1] -replace '\$\{SRVROOT\}', "$ApDir") $ApDir
    if (-not (Test-Path -LiteralPath $dr)) { Hallazgo 'htdocs' ERROR "No existe la carpeta de la web: $dr" -Arreglo $ArregloCrearCarpeta -Datos @{ Ruta = $dr } -QueHace 'crearla' }
    else { Hallazgo 'htdocs' OK "Carpeta de la web: $dr" }
  }

  # Servicios de Apache
  foreach ($s in @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object { $_.PathName -match 'httpd\.exe' })) {
    $exe = Exe-De-Servicio $s.PathName
    if (-not (Test-Path -LiteralPath $exe)) {
      Hallazgo "svc-$($s.Name)" ERROR "El servicio $($s.Name) apunta a un Apache que ya no existe" $exe -Arreglo $ArregloBorrarServicio -Datos @{ Nombre = $s.Name } -QueHace 'borrar ese servicio roto'
    }
    elseif (-not $exe.StartsWith("$X\", [StringComparison]::OrdinalIgnoreCase)) { Hallazgo "svc-$($s.Name)" $(if ($s.State -eq 'Running') { 'AVISO' } else { 'INFO' }) "Hay otro Apache instalado como servicio: $($s.Name) ($($s.State))" $exe }
    else { Hallazgo "svc-$($s.Name)" INFO "Apache de XAMPP instalado como servicio $($s.Name) ($($s.State), inicio $($s.StartMode))" }
  }

  # PID viejo
  $pidf = "$ApDir\logs\httpd.pid"
  if ((Test-Path -LiteralPath $pidf) -and -not (Procesos-Xampp 'httpd').Count) {
    Hallazgo 'httpd-pid' AVISO 'Quedó un httpd.pid de un Apache que se cerró mal' -Arreglo $ArregloPidViejo -Datos @{ Ruta = $pidf } -QueHace 'borrarlo'
  }

  # Log de errores
  $elog = "$ApDir\logs\error.log"
  if (Test-Path -LiteralPath $elog) {
    $cola = @(Get-Content -LiteralPath $elog -Tail 60 -ErrorAction SilentlyContinue)
    Detalle '--- apache\logs\error.log (últimas 60 líneas) ---'
    $cola | ForEach-Object { Detalle $_ }
    $php = @($cola -match 'PHP Startup: Unable to load dynamic library')
    if ($php.Count) {
      # El log guarda arranques antiguos: si PHP carga hoy todo bien con el mismo php.ini, es historia
      $hoy = Ejecutar $PhpExe @('-m') -Dir $PhpDir
      if ($hoy.Salida -match 'Unable to load dynamic library') { Hallazgo 'php-dll-log' AVISO 'PHP no consigue cargar alguna extensión (según el log de Apache)' (($php | Select-Object -Last 3) -join "`n") }
      else { Hallazgo 'php-dll-log' INFO 'En el log de Apache hay avisos antiguos de extensiones de PHP (ahora PHP las carga todas bien)' }
    }
  }
}

function Revisar-Php {
  Seccion '4. PHP'
  if (-not (Test-Path -LiteralPath $PhpExe)) { Hallazgo 'php' ERROR 'Falta php\php.exe' 'PHP está incompleto: hay que reinstalar XAMPP.'; return }
  $v = Ejecutar $PhpExe @('-v') -Dir $PhpDir
  if ($CodigosDll -contains $v.Codigo) { Hallazgo 'php-dll' ERROR 'PHP no puede ni ejecutarse: le falta una DLL' 'Casi siempre es Visual C++ (mira el apartado 2).'; return }
  # Con php.ini estropeado, delante de la versión salen avisos
  $linea = @(($v.Salida -split "`r?`n") -match '^PHP \d+\.\d+')[0]
  if (-not $linea) { $linea = ($v.Salida -split "`n")[0] }
  Escribir "  $linea"
  # Solo se informa: no es lo que impide que XAMPP funcione, y cambiar de PHP a medias rompería más que arregla.
  if (Php-Sin-Parche $linea) {
    if (Solo-Este-Pc ((Leer $HttpdConf) + "`n" + (Leer $SslConf))) {
      Hallazgo 'php2shell' INFO 'Este PHP tiene un fallo grave conocido (PHP2Shell), pero Apache solo contesta a este PC'
    }
    else {
      Hallazgo 'php2shell' INFO 'Este PHP tiene un fallo grave conocido (PHP2Shell): no lo dejes a la vista de otros' ("Quien llegue a este Apache por la red podría ejecutar programas en el PC. No abras sus puertos en el router y`n" +
        "apágalo al acabar. Si nadie más tiene que entrar, en httpd.conf cambia «Listen $PuertoApache» por «Listen 127.0.0.1:$PuertoApache»`n" +
        '(y lo mismo con el de httpd-ssl.conf). El arreglo de verdad es un XAMPP con PHP 8.2.35 o más nuevo.')
    }
  }

  if (-not (Test-Path -LiteralPath $PhpIni)) {
    Hallazgo 'phpini' ERROR 'Falta php\php.ini' 'Sin él, PHP arranca sin extensiones (ni mysqli) y phpMyAdmin no funciona.' -Arreglo $ArregloPhpIni -QueHace 'crearlo a partir de php.ini-development con las extensiones de siempre'
    return
  }
  $ini = Leer $PhpIni
  $ed = $null
  if ($ini -match '(?im)^\s*extension_dir\s*=\s*"?([^"\r\n;]+)"?') {
    $ed = Ruta-Abs $Matches[1].Trim() $PhpDir
    if (-not (Test-Path -LiteralPath $ed)) {
      Hallazgo 'extdir' ERROR "extension_dir apunta a una carpeta que no existe: $ed" -Arreglo $ArregloExtDir -QueHace "ponerlo en $PhpDir\ext"
    }
  }
  $m = Ejecutar $PhpExe @('-m') -Dir $PhpDir
  $avisos = @(($m.Salida -split "`n") -match 'Warning|Unable to load|Fatal')
  # Qué extensiones fallan: «Unable to load dynamic library 'x'» y, para zend_extension (xdebug), «Failed loading ...\x.dll»
  $rotas = @()
  foreach ($a in $avisos) {
    $mm = [regex]::Match($a, "Unable to load dynamic library '([^']+)'|Failed loading\s+`"?([^`"\r\n]+?\.dll)")
    if ($mm.Success) {
      $nom = if ($mm.Groups[1].Success) { $mm.Groups[1].Value } else { $mm.Groups[2].Value }
      $nom = ($nom -replace '^.*[\\/]', '') -replace '\.dll$', '' -replace '^php_', ''
      if (@('mysqli', 'pdo_mysql', 'mbstring', 'openssl') -contains $nom.ToLowerInvariant() -or $rotas -contains $nom) { continue }
      # Solo si la culpa es de la extensión: no está en una carpeta de extensiones que sí existe, o es
      # de otra versión de PHP. Con extension_dir mal (XAMPP movido) fallan todas y no se toca nada.
      $deOtraVersion = $a -match 'API=|compiled with|no es una aplicaci|not a valid Win32'
      $noEsta = $ed -and (Test-Path -LiteralPath $ed) -and -not (@("$ed\php_$nom.dll", "$ed\$nom.dll", "$ed\$nom") | Where-Object { Test-Path -LiteralPath $_ })
      if ($deOtraVersion -or $noEsta) { $rotas += $nom }
    }
  }
  $dobles = @([regex]::Matches(($avisos -join "`n"), 'Module "([^"]+)" is already loaded') | ForEach-Object { $_.Groups[1].Value } | Select-Object -Unique)
  if ($avisos.Count -and $rotas.Count) {
    Hallazgo 'php-avisos' AVISO "PHP no puede cargar estas extensiones de php.ini: $($rotas -join ', ')" (($avisos | Select-Object -First 5) -join "`n") -Arreglo $ArregloExtRotas -Datos @{ Ext = $rotas } -QueHace 'desactivarlas en php.ini (queda copia y se puede deshacer)'
  }
  elseif ($dobles.Count) {
    Hallazgo 'php-dobles' AVISO "Extensiones puestas dos veces en php.ini: $($dobles -join ', ')" 'PHP funciona, pero da un aviso cada vez que arranca.' -Arreglo $ArregloExtDobles -Datos @{ Ext = $dobles } -QueHace 'dejar solo una de cada'
  }
  elseif ($avisos.Count) { Hallazgo 'php-avisos' AVISO 'PHP da avisos al arrancar' (($avisos | Select-Object -First 5) -join "`n") }
  $faltan = @()
  foreach ($e in 'mysqli', 'pdo_mysql', 'mbstring', 'openssl') {
    if ($m.Salida -notmatch "(?im)^$e\s*$") { $faltan += $e }
  }
  if ($faltan.Count) {
    Hallazgo 'php-ext' ERROR "Faltan extensiones de PHP: $($faltan -join ', ')" 'phpMyAdmin y las webs con base de datos las necesitan.' -Arreglo $ArregloExtensiones -Datos @{ Faltan = $faltan } -QueHace 'activarlas en php.ini'
  }
  else { Hallazgo 'php-ext' OK 'Extensiones necesarias activas (mysqli, pdo_mysql, mbstring, openssl)' }

  foreach ($k in 'session.save_path', 'upload_tmp_dir') {
    if ($ini -match ('(?im)^\s*' + [regex]::Escape($k) + '\s*=\s*"?([^"\r\n;]+)"?')) {
      $dir = Ruta-Abs $Matches[1].Trim() $PhpDir
      if ($dir -and -not (Test-Path -LiteralPath $dir)) {
        Hallazgo "phpdir-$k" ERROR "No existe la carpeta de $k : $dir" 'Las sesiones y las subidas de archivos fallarán.' -Arreglo $ArregloCrearCarpeta -Datos @{ Ruta = $dir } -QueHace 'crearla'
      }
    }
  }
  Detalle '--- php.ini: líneas clave ---'
  [regex]::Matches($ini, '(?im)^\s*(extension_dir|extension\s*=\s*(mysqli|pdo_mysql|mbstring|openssl)|session\.save_path|upload_tmp_dir|date\.timezone|memory_limit|upload_max_filesize|post_max_size|max_execution_time|display_errors).*$') | ForEach-Object { Detalle $_.Value.Trim() }
}

function Revisar-Mysql {
  Seccion '5. MySQL (MariaDB)'
  if (-not (Test-Path -LiteralPath $Mysqld)) { Hallazgo 'mysqld' ERROR 'Falta mysql\bin\mysqld.exe' 'MySQL está incompleto: hay que reinstalar XAMPP.'; return }
  $v = Ejecutar $Mysqld @('--version')
  if ($CodigosDll -contains $v.Codigo) { Hallazgo 'mysqld-dll' ERROR 'MySQL no puede ni ejecutarse: le falta una DLL' 'Casi siempre es Visual C++ (mira el apartado 2).' }
  else { Escribir "  $(($v.Salida -split "`n")[0])" }
  if ($null -eq $mi) { Hallazgo 'myini' ERROR 'Falta mysql\bin\my.ini' 'Sin él MySQL no sabe dónde están los datos: hay que reinstalar o copiarlo de otro XAMPP de la misma versión.'; return }
  Escribir "  Puerto: $PuertoMy   Datos: $DataDir"
  Detalle '--- my.ini: líneas clave ---'
  [regex]::Matches($mi, '(?im)^\s*(\[[^\]]+\]|port|socket|basedir|datadir|log_error|log-error|innodb[^=]*|skip[^=\r\n]*|bind[^=]*|key_buffer|max_allowed_packet)\b.*$') | ForEach-Object { Detalle $_.Value.Trim() }

  if (Ini-Tiene $mi 'mysqld' 'skip-grant-tables') {
    Hallazgo 'skipgrant' AVISO 'my.ini tiene skip-grant-tables' 'Con eso cualquiera entra sin contraseña. Suele quedarse puesto tras recuperar la contraseña de root. Quítalo a mano cuando ya no haga falta.'
  }

  # Carpeta de datos
  if (-not (Test-Path -LiteralPath $DataDir)) {
    $cands = @(Get-ChildItem -LiteralPath $MyDir -Directory -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -ne 'backup' -and (Test-Path -LiteralPath (Join-Path $_.FullName 'ibdata1')) } | ForEach-Object { $_.FullName })
    $exp = 'Alguien la ha movido o renombrado.'
    if ($cands.Count) { $exp += "`nPosibles carpetas de datos:`n" + ($cands -join "`n") }
    Hallazgo 'datadir' ERROR "No existe la carpeta de datos de MySQL ($DataDir)" $exp -Arreglo $ArregloDatosPerdidos -Datos @{ Candidatas = $cands } -QueHace 'volver a poner una de esas carpetas como data (copiándola)' -Arriesgado
    return
  }
  if (-not (Test-Path -LiteralPath "$DataDir\ibdata1")) {
    Hallazgo 'ibdata1' ERROR 'Falta ibdata1 en la carpeta de datos' 'Sin él no arranca InnoDB.' -Arreglo $ArregloRestaurar -QueHace 'restaurar desde la copia de fábrica de XAMPP (mysql\backup)' -Arriesgado
  }
  $bases = @(Get-ChildItem -LiteralPath $DataDir -Directory -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
  Escribir "  Bases (carpetas): $($bases -join ', ')"
  Detalle '--- carpeta de datos ---'
  Get-ChildItem -LiteralPath $DataDir -ErrorAction SilentlyContinue | ForEach-Object {
    $n = $_.Name
    if ($n.Length -gt 90) { $n = $n.Substring(0, 90) + '...' }
    Detalle ('{0,-12} {1,12}  {2}' -f $_.LastWriteTime.ToString('dd/MM/yy HH:mm'), $(if ($_.PSIsContainer) { '<DIR>' } else { $_.Length }), $n)
  }

  # Réplica estropeada
  $mm = Join-Path $DataDir 'multi-master.info'
  $mmMal = $false
  $c = Leer $mm
  if ($c -and $c.Trim()) {
    if ($c -match '\[(Note|ERROR|Warning)\]|Version:|ready for connections|^\d{4}-\d{2}-\d{2}') {
      $mmMal = $true
      Hallazgo 'replica' ERROR 'multi-master.info está estropeado (tiene líneas del log dentro)' 'MariaDB cree que cada línea es un servidor del que copiar datos, falla al conectarse y se cierra ("Failed to initialize multi master structures").' -Arreglo $ArregloReplica -QueHace 'vaciarlo y borrar los archivos de réplica que ha ido creando'
    }
    else { Hallazgo 'replica' INFO "Hay réplicas configuradas en multi-master.info: $($c.Trim())" }
  }
  $basura = @(Get-ChildItem -LiteralPath $DataDir -File -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -like 'master-*.info' -or $_.Name -like 'mysql-relay-bin-*' -or $_.Name -like 'relay-log-*' })
  if ($basura.Count -and -not $mmMal -and -not ($c -and $c.Trim())) {
    Hallazgo 'replica' AVISO "Hay $($basura.Count) archivos de réplica sobrantes en data" 'Restos de una réplica que no existe. Pueden hacer que MySQL no arranque.' -Arreglo $ArregloReplica -QueHace 'borrarlos'
  }

  # Puerto
  Revisar-Puerto $PuertoMy 'MySQL de XAMPP' 'puerto-mysql' $ArregloPuertoMysql @{} 'pasar MySQL de XAMPP a otro puerto libre (3307...) y ajustar phpMyAdmin'

  # Puertos que no cuadran entre sí
  $pc = Ini-Valor $mi 'client' 'port'
  $pp = Pma-Valor $pmaTxt 'port'
  $ph = Pma-Valor $pmaTxt 'host'
  $desc = @()
  if ($pc -and [int]$pc -ne $PuertoMy) { $desc += "my.ini [client] port=$pc" }
  if ($pmaTxt -and ($ph -match '^(localhost|127\.0\.0\.1|::1)?$')) {
    $ppn = 3306
    if ($pp -match '^\d+$') { $ppn = [int]$pp }
    if ($ppn -ne $PuertoMy) { $desc += "phpMyAdmin usa el puerto $ppn" }
  }
  if ($desc.Count) {
    Hallazgo 'puertos-mysql' ERROR "MySQL escucha en el $PuertoMy, pero no todo apunta ahí" (($desc -join "`n") + "`nphpMyAdmin acabará entrando en otro MySQL o dando error de conexión.") -Arreglo $ArregloUnificarPuertos -QueHace "poner el $PuertoMy en todas partes"
  }

  # Servicios de MySQL
  foreach ($s in @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object { $_.PathName -match 'mysqld' })) {
    $exe = Exe-De-Servicio $s.PathName
    if (-not (Test-Path -LiteralPath $exe)) {
      Hallazgo "svc-$($s.Name)" ERROR "El servicio $($s.Name) apunta a un MySQL que ya no existe" $exe -Arreglo $ArregloBorrarServicio -Datos @{ Nombre = $s.Name } -QueHace 'borrar ese servicio roto'
    }
    elseif ($exe.StartsWith("$X\", [StringComparison]::OrdinalIgnoreCase)) {
      $sinU = @(RutasSinUnidad-My)
      if ($s.State -ne 'Running' -and $sinU.Count) {
        Hallazgo "svc-$($s.Name)" ERROR "El servicio $($s.Name) de MySQL no puede arrancar: my.ini usa rutas sin letra de unidad" ("Como servicio, MySQL busca sus datos en $($env:SystemDrive) en vez de en $($X.Substring(0, 2)). Líneas: " + (($sinU | ForEach-Object { $_.Trim() }) -join ' | ')) -Arreglo $ArregloRutasUnidad -Datos @{ Nombre = $s.Name; Mysql = $true } -QueHace "poner $($X.Substring(0, 2)) delante de esas rutas en my.ini y probar el servicio"
      }
      elseif ($s.State -ne 'Running' -and $s.StartMode -eq 'Auto') {
        Hallazgo "svc-$($s.Name)" AVISO "El servicio $($s.Name) de MySQL está en automático pero parado" 'El panel de XAMPP lo mostrará como servicio y no arrancará bien si el servicio falla.' -Arreglo $ArregloArrancarServicio -Datos @{ Nombre = $s.Name; Mysql = $true } -QueHace 'arrancarlo y, si falla, decir por qué'
      }
      else { Hallazgo "svc-$($s.Name)" INFO "MySQL de XAMPP instalado como servicio $($s.Name) ($($s.State), inicio $($s.StartMode))" }
    }
    else { Hallazgo "svc-$($s.Name)" INFO "Hay otro MySQL instalado: servicio $($s.Name) ($($s.State)) - $exe" }
  }

  $dup = @(Procesos-Xampp 'mysqld')
  if ($dup.Count -gt 1) {
    Hallazgo 'mysql-dup' ERROR "Hay $($dup.Count) MySQL de XAMPP abiertos a la vez" 'Se pelean por los mismos archivos ("Unable to lock ibdata1").' -Arreglo $ArregloMatarDuplicados -QueHace 'pararlos todos'
  }
}

function Revisar-Phpmyadmin {
  Seccion '6. phpMyAdmin'
  if (-not (Test-Path -LiteralPath $PmaDir)) { Hallazgo 'pma' INFO 'No hay carpeta phpMyAdmin'; return }
  if ($null -eq $pmaTxt) { Hallazgo 'pma' ERROR 'Falta phpMyAdmin\config.inc.php' 'phpMyAdmin no sabe a qué MySQL conectarse. Hay que copiarlo de un XAMPP sano.'; return }
  $auth = Pma-Valor $pmaTxt 'auth_type'
  $hst = Pma-Valor $pmaTxt 'host'
  $prt = Pma-Valor $pmaTxt 'port'
  $usr = Pma-Valor $pmaTxt 'user'
  $tieneClave = [bool](Pma-Valor $pmaTxt 'password')
  if (-not $prt) { $prt = '3306 (por defecto)' }
  $txtClave = 'no'
  if ($tieneClave) { $txtClave = 'sí' }
  Escribir "  Conexión: $hst puerto $prt, usuario $usr, modo $auth, contraseña guardada: $txtClave"
}

function Revisar-Panel {
  Seccion '7. Panel de control de XAMPP'
  $ci = Leer $CtrlIni
  if ($ci) {
    $esperado = [ordered]@{ Apache = $PuertoApache; MySQL = $PuertoMy }
    if ($PuertoSsl) { $esperado['ApacheSSL'] = $PuertoSsl }
    $mal = @{}
    foreach ($k in $esperado.Keys) {
      $v = Ini-Valor $ci 'ServicePorts' $k
      if ($v -and $v -match '^\d+$' -and [int]$v -ne $esperado[$k]) { $mal[$k] = $esperado[$k] }
    }
    if ($mal.Count) {
      Hallazgo 'ctrl-puertos' AVISO 'El panel vigila puertos que no son los de la configuración' (($mal.Keys | ForEach-Object { "$_ debería ser $($mal[$_])" }) -join "`n") -Arreglo $ArregloCtrlIni -Datos @{ Puertos = $mal } -QueHace 'actualizar xampp-control.ini'
    }
    else { Hallazgo 'ctrl-puertos' OK 'El panel vigila los puertos correctos' }
  }
  $clog = @(Get-ChildItem -LiteralPath $X -Filter 'xampp-control*.log' -File -ErrorAction SilentlyContinue)
  foreach ($f in $clog) {
    Detalle "--- $($f.Name) (últimas 50 líneas) ---"
    Get-Content -LiteralPath $f.FullName -Tail 50 -ErrorAction SilentlyContinue | ForEach-Object { Detalle $_ }
  }
  $abierto = @(Get-Process -Name 'xampp-control' -ErrorAction SilentlyContinue)
  if ($abierto.Count) { Hallazgo 'panel' INFO 'El panel de XAMPP está abierto' }
}

function Revisar-Red {
  Seccion '8. localhost y otros programas'
  try {
    $ips = @([Net.Dns]::GetHostAddresses('localhost'))
    $noLoop = @($ips | Where-Object { -not [Net.IPAddress]::IsLoopback($_) })
    if ($noLoop.Count) {
      Hallazgo 'localhost' ERROR "localhost no apunta a este equipo ($($noLoop -join ', '))" 'Alguien lo ha cambiado en el archivo hosts de Windows.' -Arreglo $ArregloHosts -QueHace 'comentar esa línea del archivo hosts'
    }
    else { Hallazgo 'localhost' OK 'localhost apunta a este equipo' }
  }
  catch { Detalle "No pude resolver localhost: $($_.Exception.Message)" }

  $otros = @()
  foreach ($s in @(Get-Service -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -match '^(W3SVC|WAS|wampapache|wampmysqld|wampmariadb|MySQL|MariaDB|Apache|httpd|nginx|postgresql|MSSQL)' })) {
    $otros += "$($s.Name) ($($s.Status)) - $($s.DisplayName)"
  }
  foreach ($d in @('C:\wamp', 'C:\wamp64', 'C:\laragon', 'C:\MAMP', 'C:\AppServ', 'C:\Program Files\MySQL')) {
    if (Test-Path -LiteralPath $d) { $otros += "Carpeta $d" }
  }
  if ($otros.Count) { Hallazgo 'otros' INFO 'Otros servidores instalados en el equipo (pueden pelearse por los puertos)' ($otros -join "`n") }

  # Cierres inesperados en el Visor de eventos (7 días)
  $ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Level = 1, 2; StartTime = (Get-Date).AddDays(-7) } -MaxEvents 3000 -ErrorAction SilentlyContinue |
    Where-Object { $_.ProviderName -match 'Apache|MariaDB|MySQL' -or ($_.ProviderName -eq 'Application Error' -and $_.Message -match 'httpd\.exe|mysqld\.exe|php') })
  $cuelgues = @($ev | Where-Object { $_.ProviderName -eq 'Application Error' })
  if ($cuelgues.Count) {
    $mods = @($cuelgues | ForEach-Object {
        if ($_.Message -match '(?im)^.*(m[oó]dulo con errores|faulting module name)[^:]*:\s*([^,\r\n]+)') { $Matches[2].Trim() }
      } | Select-Object -Unique)
    Hallazgo 'cuelgues' INFO "Apache/MySQL/PHP se han colgado $($cuelgues.Count) veces esta semana" ("Módulos culpables: " + ($mods -join ', '))
  }
  Detalle '--- Visor de eventos: errores de Apache/MySQL (7 días, máx. 15) ---'
  $ev | Select-Object -First 15 | ForEach-Object { Detalle ("{0}  {1}: {2}" -f $_.TimeCreated, $_.ProviderName, (($_.Message -split "`r?`n")[0])) }
}

# --------------------- Pruebas en marcha ---------------------

function Probar-Mysql {
  $occ = @(Ocupantes-Mysql)
  if ($occ.Count) { Detalle "--- en el puerto $PuertoMy ---"; Detalle (Describir-Ocupantes $occ) }
  if ((Procesos-Xampp 'mysqld').Count -or $occ.Count) {
    # Abierto no es lo mismo que funcionando: mysqladmin ping da 0 si responde (aunque pida contraseña)
    if (Mysql-Responde $PuertoMy) { Hallazgo 'mysql-marcha' OK "MySQL de XAMPP está en marcha (puerto $PuertoMy)"; $script:MysqlArriba = $true; return }
    Detalle '--- mysqladmin ping: no contesta ---'
    if (-not $Reparar) {
      Hallazgo 'mysql-colgado' ERROR 'MySQL de XAMPP está abierto pero colgado (no responde)' 'Suele quedarse así cuando falla al arrancar y no consigue cerrarse. 2-REPARAR.bat lo para y busca la causa.' -Arreglo $ArregloMatarDuplicados -QueHace 'pararlo'
      return
    }
    Escribir '  MySQL de XAMPP está abierto pero colgado (no responde): lo paro para probarlo de nuevo.' 'Yellow'
    Parar-Mysql
    $sigue = @(Ocupantes-Mysql)
    if ($sigue.Count) {
      Hallazgo 'mysql-zombi' ERROR 'Hay un MySQL colgado que Windows no deja cerrar' ((Describir-Ocupantes $sigue) + "`nReinicia el equipo (lo de D: no se borra) y vuelve a pasar 2-REPARAR.bat.")
      return
    }
  }
  if ($SinArranque -or -not (Test-Path -LiteralPath $Mysqld) -or $null -eq $mi -or -not (Test-Path -LiteralPath $DataDir)) { return }
  if (@(Quien-Escucha $PuertoMy).Count) { Escribir '  (No pruebo a arrancar MySQL: su puerto está ocupado)'; return }
  Escribir '  Arrancando MySQL de prueba...'
  $a = Arranque-Prueba 60
  if (-not $a.Proc) { Hallazgo 'mysql-arranca' ERROR 'No se pudo lanzar mysqld.exe' $a.Texto; return }
  if (-not $a.Ok) {
    # Al primer arranque MariaDB marca y repara tablas dañadas aunque ese intento falle: probar otra vez
    if (-not $a.Proc.HasExited) { Stop-Process -Id $a.Proc.Id -Force -ErrorAction SilentlyContinue }
    foreach ($o in @(Ocupantes-Mysql)) { Stop-Process -Id $o.Pid -Force -ErrorAction SilentlyContinue }
    Detalle '--- primer intento de arranque (falló) ---'
    Detalle $a.Texto
    Start-Sleep -Seconds 3
    Escribir '  No arrancó a la primera; segundo intento...'
    $a2 = Arranque-Prueba 60
    if ($a2.Proc) {
      if ($a2.Ok) { Escribir '  Arrancó al segundo intento (MariaDB reparó algo en el primero).' 'Yellow' }
      $a = $a2
    }
  }
  $p = $a.Proc
  $ok = $a.Ok
  if ($ok) {
    $script:MysqlArriba = $true; $script:MysqlDePrueba = $true
    Hallazgo 'mysql-arranca' OK "MySQL arranca bien (puerto $PuertoMy)"
  }
  else {
    if (-not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue }
    if ($a.Texto -match 'medio arrancar') {
      Hallazgo 'mysql-arranca' ERROR 'MySQL se queda a medio arrancar (abre el puerto pero nunca termina)' 'Lo de antes de colgarse sale en el análisis del log, justo debajo.'
      Hallazgo 'mysql-sistema' ERROR 'Probablemente las tablas internas de MySQL están dañadas' 'Se cuelga justo después de abrir el puerto, que es cuando carga usuarios y permisos.' -Arreglo $ArregloSistema -QueHace 'rehacer aria_log, reparar con aria_chk y, si no basta, preguntar para reponerlas desde mysql\backup (vuestras bases no se tocan)'
    }
    else { Hallazgo 'mysql-arranca' ERROR 'MySQL no consigue arrancar (se cierra solo)' 'El motivo sale en el análisis del log, justo debajo.' }
    # Segundo intento con --console: lo que dice MySQL en este arranque, aunque no llegue a escribir su log
    Start-Sleep -Seconds 2
    if (-not @(Quien-Escucha $PuertoMy).Count) {
      Escribir '  Repitiendo el arranque en modo consola para ver el error en directo (unos segundos)...'
      $r = Ejecutar $Mysqld @("--defaults-file=$MyIni", '--standalone', '--console') -Segundos 20 -Dir $X
      $script:SalidaConsola = $r.Salida
      Detalle "--- mysqld --console (código $($r.Codigo)) ---"
      Detalle $r.Salida
      foreach ($q in (Procesos-Xampp 'mysqld')) { Stop-Process -Id $q.Id -Force -ErrorAction SilentlyContinue }
    }
  }
}

function Probar-ConsultaMysql {
  if (-not $MysqlArriba -or -not (Test-Path -LiteralPath $MysqlCli)) { return }
  $r = Ejecutar $MysqlCli @('-u', 'root', '-h', '127.0.0.1', '-P', "$PuertoMy", '--connect-timeout=5', '-e', 'SELECT VERSION(); SHOW DATABASES;') -Segundos 20
  if ($r.Codigo -eq 0) {
    $script:RootSinClave = $true
    Hallazgo 'mysql-consulta' OK 'MySQL responde (entrando como root sin contraseña)'
    Detalle '--- SELECT VERSION(); SHOW DATABASES; ---'
    Detalle $r.Salida
  }
  elseif ($r.Salida -match '1045|Access denied') {
    # 1045 puede ser «root tiene contraseña» o «no existe root» (si quedan otros usuarios de localhost).
    # Para saberlo se mira la tabla de usuarios con MySQL aparte (sin cargar permisos); solo si el
    # MySQL lo he arrancado yo o estoy reparando (si lo tenía abierto el alumno, en diagnóstico no lo paro)
    $estado = ''
    if ($MysqlDePrueba -or $Reparar) {
      Parar-Mysql
      $estado = Root-Estado
      $a = Arranque-Prueba 60
      if ($a.Ok) { $script:MysqlDePrueba = $true } else { $script:MysqlArriba = $false }
    }
    if ($estado -eq 'falta') {
      $script:RootSinClave = $null
      Hallazgo 'mysql-host' ERROR 'No existe el usuario root de MySQL para este equipo' ("Lo han borrado o cambiado (su «Host») desde phpMyAdmin. phpMyAdmin dará «#1045 Access denied». Vuestras bases no se tocan.`n" + $r.Salida) -Arreglo $ArregloRoot -QueHace 'volver a crear root para localhost, 127.0.0.1 y ::1 sin contraseña (como viene XAMPP), con copia de los datos antes'
    }
    else {
      $script:RootSinClave = $false
      Hallazgo 'mysql-consulta' INFO 'root de MySQL tiene contraseña (no la sé, así que no entro)'
    }
  }
  elseif ($r.Salida -match '1820|SET PASSWORD before|password has expired|1862') {
    Hallazgo 'mysql-host' ERROR 'La contraseña de root de MySQL ha caducado' ("phpMyAdmin y las webs dan «You must SET PASSWORD before executing this statement».`n" + $r.Salida) -Arreglo $ArregloRoot -QueHace 'quitar la caducidad de root (sin cambiar su contraseña), con copia de los datos antes'
  }
  elseif ($r.Salida -match '1130|not allowed to connect') {
    Hallazgo 'mysql-host' ERROR 'MySQL no deja entrar desde este equipo: falta el usuario root de localhost' ("Suele pasar si se borra o se cambia el usuario root (su «Host») desde phpMyAdmin. Vuestras bases no se tocan.`n" + $r.Salida) -Arreglo $ArregloRoot -QueHace 'volver a crear root para localhost, 127.0.0.1 y ::1 sin contraseña (como viene XAMPP), con copia de los datos antes'
  }
  else { Hallazgo 'mysql-consulta' ERROR 'MySQL está en marcha pero no responde a consultas' $r.Salida }
}

function Revisar-PmaClave {
  if ($null -eq $RootSinClave -or $null -eq $pmaTxt) { return }
  $auth = Pma-Valor $pmaTxt 'auth_type'
  $usr = Pma-Valor $pmaTxt 'user'
  $tieneClave = [bool](Pma-Valor $pmaTxt 'password')
  if ($auth -ne 'config' -or $usr -ne 'root') { return }
  if ($RootSinClave -and $tieneClave) {
    Hallazgo 'pma-clave' ERROR 'phpMyAdmin usa una contraseña para root, pero root no tiene contraseña' 'phpMyAdmin dará "Access denied".' -Arreglo $ArregloPmaClaveVacia -QueHace 'quitar la contraseña de config.inc.php'
  }
  elseif (-not $RootSinClave -and -not $tieneClave) {
    Hallazgo 'pma-clave' ERROR 'root tiene contraseña, pero phpMyAdmin intenta entrar sin ella' 'phpMyAdmin dará "#1045 Access denied for user root@localhost".' -Arreglo $ArregloPmaCookie -QueHace 'hacer que phpMyAdmin pida usuario y contraseña al entrar'
  }
}

function Analizar-LogMysql {
  $consola = [bool]($SalidaConsola -and $SalidaConsola -match '\[(ERROR|Note|Warning)\]|unknown|Aborting')
  if (-not $consola -and -not (Test-Path -LiteralPath $LogErr)) { Hallazgo 'mysql-log' INFO "No hay log de MySQL todavía ($LogErr)"; return }
  if ($consola) {
    $lineas = @($SalidaConsola -split "`r?`n")
    $LogErr = 'salida de mysqld --console (arranque de ahora)'
  }
  else {
    $lineas = @(Get-Content -LiteralPath $LogErr -Tail 800 -ErrorAction SilentlyContinue)
    Detalle "(Última escritura del log: $((Get-Item -LiteralPath $LogErr).LastWriteTime.ToString('dd/MM/yy HH:mm:ss')); ahora: $((Get-Date).ToString('dd/MM/yy HH:mm:ss')))"
  }
  $ini = -1
  for ($i = $lineas.Count - 1; $i -ge 0; $i--) { if ($lineas[$i] -match 'Starting MariaDB|Starting MySQL|starting as process') { $ini = $i; break } }
  if ($ini -ge 0) { $ult = @($lineas[$ini..($lineas.Count - 1)]) } else { $ult = @($lineas | Select-Object -Last 80) }
  Detalle "--- $LogErr : último arranque ---"
  $ult | ForEach-Object { Detalle $_ }
  $txt = $ult -join "`n"
  $aborta = $txt -match '\[ERROR\] Aborting'
  if (-not $aborta -and $txt -match 'ready for connections') { Hallazgo 'mysql-log' OK 'El último arranque de MySQL terminó bien' }

  $reglas = @(
    @{ Rx = 'Failed to initialize multi master structures'; Id = 'replica'; Titulo = 'MySQL se cierra por la réplica estropeada (multi-master.info)'; Exp = ''; A = $ArregloReplica; Q = 'vaciar multi-master.info y borrar los archivos de réplica'; R = $false },
    @{ Rx = 'Bind on TCP/IP port|another mysqld server running on port|Can''t start server: Bind'; Id = 'puerto-mysql'; Titulo = 'MySQL no puede usar su puerto: otro programa lo tiene'; Exp = ''; A = $ArregloPuertoMysql; Q = 'pasar MySQL de XAMPP a otro puerto libre'; R = $false },
    @{ Rx = 'Unable to lock .*ibdata1|another mysqld process using the same InnoDB'; Id = 'mysql-dup'; Titulo = 'Otro MySQL está usando los mismos archivos (ibdata1 bloqueado)'; Exp = 'Suele ser un MySQL de XAMPP que se quedó abierto.'; A = $ArregloMatarDuplicados; Q = 'pararlos todos'; R = $false },
    @{ Rx = 'Operating system error number 5|must be writable|Errcode: 13|Permission denied|Access is denied|Acceso denegado'; Id = 'mysql-permisos'; Titulo = 'MySQL no tiene permiso para escribir sus archivos'; Exp = ''; A = $ArregloPermisos; Q = 'dar permiso de modificar al grupo Usuarios'; R = $false },
    @{ Rx = 'No space left|Disk is full|Errcode: 28'; Id = 'mysql-disco'; Titulo = 'MySQL se ha quedado sin espacio en disco'; Exp = 'Hay que liberar espacio.'; A = $null; Q = ''; R = $false },
    @{ Rx = 'unknown variable|unknown option|Found option without preceding group'; Id = 'myini-opcion'; Titulo = 'my.ini tiene una opción mal escrita o que esta versión no conoce'; Exp = 'Mira la línea exacta en el log (en el informe) y corrígela o coméntala con #.'; A = $null; Q = ''; R = $false },
    @{ Rx = 'Can''t find messagefile|errmsg\.sys'; Id = 'mysql-basedir'; Titulo = 'MySQL no encuentra sus archivos (basedir mal)'; Exp = 'Suele ser porque XAMPP se movió de carpeta (mira el apartado 1).'; A = $null; Q = ''; R = $false },
    @{ Rx = 'Aria recovery failed|aria_chk|Aria engine|marked as crashed|Could not get an exclusive lock'; Id = 'aria'; Titulo = 'Los registros de Aria (tablas internas de MySQL) están dañados'; Exp = 'Pasa cuando el equipo se apaga de golpe con MySQL abierto.'; A = $ArregloAria; Q = 'borrar los aria_log (MariaDB los rehace y repara las tablas)'; R = $false },
    @{ Rx = 'Can''t open and lock privilege tables|Table ''mysql\.\w+'' doesn''t exist|mysql\.user table is damaged|Incorrect file format ''(user|db|global_priv|plugin|proxies_priv)''|Could not open mysql\.plugin|Incorrect file format|wrong checksum|error 176|mysql\\\w+'' is marked as crashed'; Id = 'mysql-sistema'; Titulo = 'Las tablas internas de MySQL (usuarios, permisos) están dañadas'; Exp = 'Si solo falla Aria, se arregla al rehacer los aria_log; si las tablas están dañadas de verdad, hay que repararlas o reponerlas de fábrica.'; A = $ArregloSistema; Q = 'rehacer aria_log, reparar con aria_chk y, si no basta, preguntar para reponerlas desde mysql\backup (vuestras bases no se tocan)'; R = $false },
    @{ Rx = 'Database page corruption|database may be corrupt|Corrupted page|Plugin initialization aborted|Missing MLOG_CHECKPOINT|Header page consists of zero bytes|Plugin ''InnoDB'' (registration as a STORAGE ENGINE failed|init function returned error)|Unknown/unsupported storage engine: InnoDB|Tablespace .* was not found|ib_logfile0 is of different size'; Id = 'innodb'; Titulo = 'InnoDB (donde están vuestras tablas) está dañado'; Exp = 'Es el clásico "MySQL shutdown unexpectedly". El arreglo oficial de XAMPP es restaurar desde mysql\backup conservando vuestras bases.'; A = $ArregloRestaurar; Q = 'restauración oficial de XAMPP (data_old + mysql\backup + vuestras bases)'; R = $true },
    @{ Rx = 'Cannot allocate memory for the buffer pool|Out of memory'; Id = 'mysql-memoria'; Titulo = 'MySQL no consigue la memoria que pide'; Exp = 'Revisa innodb_buffer_pool_size en my.ini (en XAMPP suele ser 16M).'; A = $null; Q = ''; R = $false }
  )
  $reconocido = $false
  $ultR = @($ult | Where-Object { $_ -notmatch '\[Note\]' })
  # La pareja «LSN ... is in the future» + «database may be corrupt or you may have copied» sale tras la
  # restauración oficial con MySQL funcionando: si no se cierra, no es avería (ver la regla de más abajo)
  if (-not $aborta -and ($ultR -join "`n") -match 'is in the future') { $ultR = @($ultR | Where-Object { $_ -notmatch 'may be corrupt or you may have copied' }) }
  $txtR = $ultR -join "`n"
  foreach ($r in $reglas) {
    if ($txtR -match $r.Rx) {
      $reconocido = $true
      $lin = @($ultR -match $r.Rx | Select-Object -Last 2) -join "`n"
      $exp = $r.Exp
      if ($lin) { $exp = ($exp + "`nEn el log: " + $lin).Trim() }
      if ($r.A) {
        if ($r.R) { Hallazgo $r.Id ERROR $r.Titulo $exp -Arreglo $r.A -QueHace $r.Q -Arriesgado }
        else { Hallazgo $r.Id ERROR $r.Titulo $exp -Arreglo $r.A -QueHace $r.Q }
      }
      else { Hallazgo $r.Id ERROR $r.Titulo $exp }
    }
  }
  # «LSN ... is in the future»: normal tras la restauración oficial (ibdata1 de antes con registro nuevo).
  # Si MySQL arranca, no es avería (se va solo con el uso); si se cierra, sí
  if ($txtR -match 'is in the future') {
    if ($aborta) { $reconocido = $true; Hallazgo 'innodb' ERROR 'InnoDB (donde están vuestras tablas) está dañado' 'Es el clásico "MySQL shutdown unexpectedly".' -Arreglo $ArregloRestaurar -QueHace 'restauración oficial de XAMPP (data_old + mysql\backup + vuestras bases)' -Arriesgado }
    else { Hallazgo 'innodb-lsn' INFO 'InnoDB avisa de «log sequence number ... is in the future»' 'Pasa después de una restauración de XAMPP. MySQL funciona; el aviso desaparece solo con el uso.' }
  }
  if ($aborta -and -not $reconocido) {
    $errs = @($ult -match '\[ERROR\]' | Select-Object -Last 6) -join "`n"
    Hallazgo 'mysql-desconocido' ERROR 'MySQL se cierra al arrancar por un motivo que no reconozco' ("Errores del log:`n" + $errs + "`nEl log completo del último arranque está en el informe.")
  }
}

function Probar-Apache {
  if ((Procesos-Xampp 'httpd').Count) { Hallazgo 'apache-marcha' OK "Apache de XAMPP está en marcha (puerto $PuertoApache)"; $script:ApacheArriba = $true }
  elseif ($SinArranque -or -not (Test-Path -LiteralPath $Httpd)) { return }
  elseif (@(Quien-Escucha $PuertoApache | Where-Object { -not $_.EsXampp }).Count -or ($PuertoSsl -and @(Quien-Escucha $PuertoSsl | Where-Object { -not $_.EsXampp }).Count)) {
    Escribir '  (No pruebo a arrancar Apache: sus puertos están ocupados)'
    return
  }
  else {
    Escribir '  Arrancando Apache de prueba...'
    try { $p = Start-Process -FilePath $Httpd -WorkingDirectory $X -WindowStyle Hidden -PassThru }
    catch { Hallazgo 'apache-arranca' ERROR 'No se pudo lanzar httpd.exe' $_.Exception.Message; return }
    $ok = Esperar-Puerto $PuertoApache $p 12
    if ($ok) { Start-Sleep -Seconds 2; if ($p.HasExited) { $ok = $false } }
    if ($ok) { $script:ApacheArriba = $true; $script:ApacheDePrueba = $true; Hallazgo 'apache-arranca' OK "Apache arranca bien (puerto $PuertoApache)" }
    else {
      foreach ($q in (Procesos-Xampp 'httpd')) { Stop-Process -Id $q.Id -Force -ErrorAction SilentlyContinue }
      $cola = @(Get-Content -LiteralPath "$ApDir\logs\error.log" -Tail 8 -ErrorAction SilentlyContinue) -join "`n"
      Hallazgo 'apache-arranca' ERROR 'Apache no consigue arrancar' ("Últimas líneas de apache\logs\error.log:`n" + $cola)
      return
    }
  }

  # Pruebas por HTTP
  $urlBase = "http://localhost:$PuertoApache"
  if ($PuertoApache -eq 80) { $urlBase = 'http://localhost' }
  foreach ($ruta in @('/', '/phpmyadmin/')) {
    $url = $urlBase + $ruta
    $codigo = 0; $cuerpo = ''
    try {
      $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 15
      $codigo = [int]$resp.StatusCode; $cuerpo = [string]$resp.Content
    }
    catch {
      if ($_.Exception.Response) {
        $codigo = [int]$_.Exception.Response.StatusCode
        try { $sr = New-Object IO.StreamReader($_.Exception.Response.GetResponseStream()); $cuerpo = $sr.ReadToEnd() } catch { }
      }
      else { $cuerpo = $_.Exception.Message }
    }
    if ($ruta -eq '/') {
      if ($codigo -eq 200) { Hallazgo 'http-web' OK "La web responde: $url" }
      else { Hallazgo 'http-web' ERROR "La web no responde bien: $url (código $codigo)" $cuerpo.Substring(0, [Math]::Min(300, $cuerpo.Length)) }
      continue
    }
    if ($codigo -eq 0) { Hallazgo 'http-pma' ERROR "phpMyAdmin no responde: $url" $cuerpo; continue }
    $err = [regex]::Match($cuerpo, '(mysqli::real_connect\(\)[^<]{0,200}|#1045[^<]{0,150}|#2002[^<]{0,150}|Access denied[^<]{0,120}|Cannot connect[^<]{0,120}|No se puede conectar[^<]{0,120}|Fatal error[^<]{0,200}|extension is missing[^<]{0,120}|Falta la extensi[^<]{0,120})')
    if ($codigo -eq 403) { Hallazgo 'http-pma' AVISO 'phpMyAdmin devuelve 403 (prohibido)' 'Mira "Require local" en apache\conf\extra\httpd-xampp.conf.' }
    elseif ($err.Success) { Hallazgo 'http-pma' ERROR 'phpMyAdmin abre pero da error' ($err.Value -replace '\s+', ' ') }
    elseif ($codigo -eq 200 -and $cuerpo -match 'phpMyAdmin') { Hallazgo 'http-pma' OK "phpMyAdmin abre: $url" }
    else { Hallazgo 'http-pma' AVISO "phpMyAdmin responde con código $codigo" }
  }
}

function Parar-Pruebas {
  if ($ApacheDePrueba) {
    Parar-Apache
    $script:ApacheDePrueba = $false
  }
  if ($MysqlDePrueba) {
    Parar-Mysql
    $script:MysqlDePrueba = $false
  }
}

function Revisar-Todo {
  $script:Hallazgos.Clear()
  Cargar-Config
  Revisar-Sistema
  Revisar-Dependencias
  Revisar-Apache
  Revisar-Php
  Revisar-Mysql
  Revisar-Phpmyadmin
  Revisar-Panel
  Revisar-Red
  Seccion '9. Prueba en marcha'
  if ($SinArranque) { Escribir '  (Saltada: -SinArranque)' }
  Probar-Mysql
  Probar-ConsultaMysql
  Analizar-LogMysql
  Revisar-PmaClave
  Probar-Apache
  Parar-Pruebas
}

function Resumen([string]$Titulo) {
  Seccion $Titulo
  $e = @($Hallazgos | Where-Object { $_.Nivel -eq 'ERROR' })
  $a = @($Hallazgos | Where-Object { $_.Nivel -eq 'AVISO' })
  if (-not $e.Count -and -not $a.Count) { Escribir '  Todo correcto: no he visto ningún problema.' 'Green' }
  foreach ($h in $e) { Escribir "  ERROR  $($h.Titulo)" 'Red' }
  foreach ($h in $a) { Escribir "  AVISO  $($h.Titulo)" 'Yellow' }
  return ($e.Count + $a.Count)
}

# =====================================================================
#  Programa principal
# =====================================================================

Seccion ("XAMPP - {0} - {1} - {2}" -f $Modo.ToUpper(), $env:COMPUTERNAME, (Get-Date -Format 'dd/MM/yyyy HH:mm'))
if (-not $EsAdmin) {
  Escribir 'Aviso: no se está ejecutando como administrador. Algunas comprobaciones saldrán incompletas.' 'Yellow'
  if ($Reparar -or $Modo -eq 'deshacer') { Escribir 'Para reparar o deshacer hace falta administrador. Usa 2-REPARAR.bat o 3-DESHACER.bat (lo piden solos).' 'Red'; exit 1 }
}

# Buscar XAMPP
$candidatos = New-Object System.Collections.ArrayList
if ($Xampp) { [void]$candidatos.Add($Xampp) }
foreach ($d in @(Get-CimInstance Win32_LogicalDisk -ErrorAction SilentlyContinue | Where-Object { ($_.DriveType -eq 3 -or $_.DriveType -eq 2) -and $_.Size })) {
  [void]$candidatos.Add("$($d.DeviceID)\xampp")
  # Instalaciones con otro nombre o un nivel más abajo: D:\xampp2, D:\Programas\xampp, C:\Program Files\xampp...
  foreach ($c in @(Get-ChildItem -LiteralPath "$($d.DeviceID)\" -Directory -Force -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -notmatch '^(Windows|\$Recycle\.Bin|System Volume Information|ProgramData|Recovery)$' })) {
    if ($c.Name -match 'xampp') { [void]$candidatos.Add($c.FullName) }
    foreach ($h in @(Get-ChildItem -LiteralPath $c.FullName -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -match 'xampp' })) {
      [void]$candidatos.Add($h.FullName)
    }
  }
}
# Lo que el instalador de XAMPP deja apuntado en el registro
foreach ($k in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
  foreach ($e in @(Get-ItemProperty -Path $k -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -match 'xampp' })) {
    if ($e.InstallLocation) { [void]$candidatos.Add([string]$e.InstallLocation) }
    elseif ($e.UninstallString -match '^"?(.+?)\\uninstall\.exe') { [void]$candidatos.Add($Matches[1]) }
  }
}
foreach ($k in @('HKLM:\SOFTWARE\xampp', 'HKLM:\SOFTWARE\WOW6432Node\xampp')) {
  $e = Get-ItemProperty -Path $k -ErrorAction SilentlyContinue
  if ($e -and $e.Install_Dir) { [void]$candidatos.Add([string]$e.Install_Dir) }
}
foreach ($s in @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object { $_.PathName -match '\\(apache|mysql)\\bin\\' })) {
  if ((Exe-De-Servicio $s.PathName) -match '^(.+?)\\(apache|mysql)\\bin\\') { [void]$candidatos.Add($Matches[1]) }
}
foreach ($pr in @(Get-CimInstance Win32_Process -Filter "Name='xampp-control.exe' OR Name='httpd.exe' OR Name='mysqld.exe'" -ErrorAction SilentlyContinue)) {
  if ($pr.ExecutablePath -match '^(.+?)\\(apache|mysql)\\bin\\') { [void]$candidatos.Add($Matches[1]) }
  elseif ($pr.ExecutablePath -match '^(.+)\\xampp-control\.exe$') { [void]$candidatos.Add($Matches[1]) }
}
$vistos = @{}
$lista = @()
foreach ($c in $candidatos) {
  $n = $c.TrimEnd('\')
  if ($vistos.ContainsKey($n.ToLowerInvariant())) { continue }
  $vistos[$n.ToLowerInvariant()] = 1
  if ((Test-Path -LiteralPath "$n\xampp-control.exe") -or ((Test-Path -LiteralPath "$n\properties.ini") -and (Test-Path -LiteralPath "$n\apache\bin\httpd.exe"))) { $lista += $n }
}
if (-not $lista.Count) {
  Escribir 'No encuentro XAMPP en este equipo (busqué \xampp en todas las unidades y en los servicios).' 'Red'
  Escribir 'Si está en otra carpeta, ábrelo así desde PowerShell:'
  Escribir "  powershell -ExecutionPolicy Bypass -File `"$($MyInvocation.MyCommand.Path)`" -Modo $Modo -Xampp D:\ruta\xampp"
  exit 1
}
# En el aula, C: (la del sistema) está congelada: el XAMPP bueno es el de otra unidad (D:).
# Orden: el que se pidió con -Xampp, luego los que no están en la unidad del sistema.
$SisUnidad = $env:SystemDrive.ToUpperInvariant()
$lista = @($lista | Sort-Object @{ Expression = { -not ($Xampp -and (Misma-Ruta $_ $Xampp.TrimEnd('\'))) } }, @{ Expression = { $_.Substring(0, 2).ToUpperInvariant() -eq $SisUnidad } }, @{ Expression = { $_ } })
$X = $lista[0]
$OtrosXampp = @($lista | Select-Object -Skip 1)
if ($OtrosXampp.Count) {
  Escribir "He encontrado $($lista.Count) XAMPP en este equipo:"
  foreach ($l in $lista) {
    $m = ''
    if ($l -eq $X) { $m = '  <- reviso este' }
    elseif ($l.Substring(0, 2).ToUpperInvariant() -eq $SisUnidad) { $m = '  (en la unidad del sistema, congelada en el aula)' }
    Escribir "  $l$m"
  }
  Escribir '  (Para revisar otro: -Xampp "<carpeta>" desde PowerShell.)'
}

# Todas las rutas salen de $X (se recalculan si XAMPP se mueve a D:)
function Fijar-Rutas([string]$Raiz) {
  $script:X = $Raiz
  $script:ApDir = "$Raiz\apache"; $script:MyDir = "$Raiz\mysql"; $script:PhpDir = "$Raiz\php"; $script:PmaDir = "$Raiz\phpMyAdmin"
  $script:Httpd = "$ApDir\bin\httpd.exe"; $script:PhpExe = "$PhpDir\php.exe"
  $script:Mysqld = "$MyDir\bin\mysqld.exe"; $script:MysqlCli = "$MyDir\bin\mysql.exe"; $script:MysqlAdmin = "$MyDir\bin\mysqladmin.exe"
  $script:HttpdConf = "$ApDir\conf\httpd.conf"; $script:SslConf = "$ApDir\conf\extra\httpd-ssl.conf"
  $script:MyIni = "$MyDir\bin\my.ini"; $script:PhpIni = "$PhpDir\php.ini"; $script:PmaConf = "$PmaDir\config.inc.php"
  $script:CtrlIni = "$Raiz\xampp-control.ini"; $script:PropIni = "$Raiz\properties.ini"
  $script:DirCopias = "$Raiz\_copias_reparacion\$TS"
  # Registros de la herramienta (logs, usuarios guardados): junto a las copias, pero 3-DESHACER no los «devuelve»
  $script:DirRegistros = "$DirCopias\_registros"
  $script:MysqlDump = "$MyDir\bin\mysqldump.exe"
  $script:UsuariosSql = $null
  $script:CopiaDatos = $null
}
Fijar-Rutas $X

if ($Modo -eq 'deshacer') {
  Cargar-Config
  Deshacer
  Escribir ''
  Escribir "Informe guardado en: $Informe" 'Cyan'
  exit 0
}

# ¿Qué estaba en marcha al empezar? (para dejarlo igual al terminar)
$ApacheAlEmpezar = [bool](Procesos-Xampp 'httpd').Count
$MysqlAlEmpezar = [bool](Procesos-Xampp 'mysqld').Count
if ($MysqlAlEmpezar -and (Test-Path -LiteralPath $MysqlAdmin)) {
  $PuertoIni = Ini-Valor (Leer $MyIni) 'mysqld' 'port'
  if (-not $PuertoIni) { $PuertoIni = '3306' }
  if ((Ejecutar $MysqlAdmin @('-u', 'root', '-h', '127.0.0.1', '-P', "$PuertoIni", '--connect-timeout=5', 'ping') -Segundos 15).Codigo -ne 0) { $MysqlAlEmpezar = $false }
}

Revisar-Todo
$pendientes = Resumen 'RESUMEN DEL DIAGNÓSTICO'

if (-not $Reparar) {
  if (@($Hallazgos | Where-Object { $_.Arreglo -and $_.Nivel -ne 'OK' }).Count) { Escribir '  Lo que lleva "-> Arreglo" lo puede hacer 2-REPARAR.bat.' 'Cyan' }
}
else {
  $SvcAlEmpezar = @(Servicios-De $X | Where-Object { $_.State -eq 'Running' } | ForEach-Object { $_.Name })
  $PanelCerrado = $false
  $quedan = $pendientes
  $hubo = $false
  for ($pasada = 1; $pasada -le 3; $pasada++) {
    $arreglos = @($Hallazgos | Where-Object { $_.Arreglo -and ($_.Nivel -eq 'ERROR' -or $_.Nivel -eq 'AVISO') })
    # Mover XAMPP a D: va solo (lo demás apunta a la carpeta vieja); pasar datos de otro XAMPP, al final
    $excl = @($arreglos | Where-Object { $_.Datos.Exclusivo })
    if ($excl.Count) { $arreglos = $excl }
    else { $arreglos = @($arreglos | Where-Object { -not $_.Datos.Ultimo }) + @($arreglos | Where-Object { $_.Datos.Ultimo }) }
    if (-not $arreglos.Count) {
      if ($pasada -eq 1) {
        if ($pendientes) { Escribir '  Lo que queda no tiene arreglo automático: mira la explicación de cada punto.' 'Yellow' }
        else { Escribir '  No hay nada que reparar.' 'Green' }
      }
      break
    }
    $hubo = $true
    Seccion "REPARANDO (pasada $pasada de 3)"
    Escribir "  Copias de lo que se modifique: $DirCopias"
    # El panel lee xampp-control.ini al abrirse (el botón Admin usa ese puerto de Apache) y lo vuelve a
    # guardar al cerrarse: abierto durante la reparación, se quedaría con los puertos viejos
    foreach ($pc in @(Get-Process -Name 'xampp-control' -ErrorAction SilentlyContinue)) {
      [void]$pc.CloseMainWindow(); [void]$pc.WaitForExit(8000)
      if (-not $pc.HasExited) { Stop-Process -Id $pc.Id -Force -ErrorAction SilentlyContinue }
      $PanelCerrado = $true
      Escribir '  He cerrado el panel de XAMPP (lo vuelvo a abrir al terminar).'
    }
    Parar-Apache
    Parar-Mysql
    foreach ($h in $arreglos) {
      Escribir ''
      Escribir "-> $($h.Titulo)" 'White'
      Escribir "   ($($h.QueHace))"
      try { & $h.Arreglo $h.Datos }
      catch { Escribir "        Falló: $($_.Exception.Message)" 'Red' }
    }
    if ($CopiaDatos) { Escribir ''; Escribir "  Copia de seguridad de los datos de MySQL: $CopiaDatos" 'Cyan' }

    Seccion "COMPROBACIÓN DESPUÉS DE LA PASADA $pasada"
    Revisar-Todo
    $quedan = Resumen "RESULTADO DE LA PASADA $pasada"
    $conArreglo = @($Hallazgos | Where-Object { $_.Arreglo -and ($_.Nivel -eq 'ERROR' -or $_.Nivel -eq 'AVISO') })
    if (-not $quedan -or -not $conArreglo.Count) { break }
    # Si queda exactamente lo mismo que se acaba de arreglar, otra pasada haría lo mismo: no se repite
    $antes = (@($arreglos | ForEach-Object { $_.Id }) | Sort-Object) -join '|'
    $ahora = (@($conArreglo | ForEach-Object { $_.Id }) | Sort-Object) -join '|'
    if ($antes -eq $ahora) { Escribir '  Lo que queda no se ha arreglado con esta pasada y repetirla no cambiaría nada.' 'Yellow'; break }
    if ($pasada -lt 3) { Escribir "  Queda algo con arreglo: otra pasada." 'Yellow' }
  }

  # Dejar en marcha lo que lo estaba al empezar (servicios de XAMPP como servicios)
  foreach ($s in $SvcAlEmpezar) {
    if ((Get-Service -Name $s -ErrorAction SilentlyContinue).Status -ne 'Running') {
      Start-Service -Name $s -ErrorAction SilentlyContinue
      Escribir "  Servicio $s vuelto a arrancar (estaba en marcha al empezar)."
    }
  }
  if ($ApacheAlEmpezar -and -not (Procesos-Xampp 'httpd').Count) {
    Start-Process -FilePath $Httpd -WorkingDirectory $X -WindowStyle Hidden | Out-Null
    Escribir '  Apache vuelto a arrancar (estaba en marcha al empezar).'
  }
  if ($MysqlAlEmpezar -and -not (Procesos-Xampp 'mysqld').Count) {
    [void](Lanzar-Mysqld $Mysqld @("--defaults-file=`"$MyIni`"", '--standalone') $X)
    Escribir '  MySQL vuelto a arrancar (estaba en marcha al empezar).'
  }

  if ($PanelCerrado -and (Test-Path -LiteralPath "$X\xampp-control.exe")) {
    Start-Process -FilePath "$X\xampp-control.exe" -WorkingDirectory $X -ErrorAction SilentlyContinue
    Escribir '  Panel de XAMPP abierto otra vez (ya con la configuración nueva).'
  }

  # Veredicto
  Escribir ''
  if (-not $quedan) {
    Escribir '  ##################################################' 'Green'
    Escribir '  ##   TODO BIEN: XAMPP funciona                  ##' 'Green'
    Escribir '  ##################################################' 'Green'
    Escribir "  Abre el panel ($X\xampp-control.exe) y dale a Start en Apache y MySQL." 'Green'
    if ($PuertoApache -and "$PuertoApache" -ne '80') {
      Escribir "  OJO: Apache está en el puerto $PuertoApache (el 80 lo tiene otro programa). La web es http://localhost:$PuertoApache/" 'Yellow'
      Escribir "  y phpMyAdmin http://localhost:$PuertoApache/phpmyadmin/ (el botón Admin del panel ya va ahí)." 'Yellow'
    }
    if (@($Hallazgos | Where-Object { $_.Id -eq 'mysql-consulta' -and $_.Titulo -match 'tiene contraseña' }).Count) {
      Escribir '  OJO: root de MySQL tiene contraseña (alguien se la ha puesto; no la quito). phpMyAdmin la pide al' 'Yellow'
      Escribir '  entrar, y las webs que entran como root sin contraseña tienen que usarla.' 'Yellow'
    }
  }
  else {
    Escribir '  ##################################################' 'Red'
    Escribir '  ##   QUEDA ALGO: trae el informe                ##' 'Red'
    Escribir '  ##################################################' 'Red'
    foreach ($h in @($Hallazgos | Where-Object { $_.Nivel -eq 'ERROR' -or $_.Nivel -eq 'AVISO' })) { Escribir "  - $($h.Titulo)" 'Red' }
  }
  if ($hubo) { Escribir '  Si algo ha ido a peor: 3-DESHACER.bat devuelve la configuración a como estaba.' 'Cyan' }
}

Escribir ''
Escribir "Informe guardado en: $Informe" 'Cyan'

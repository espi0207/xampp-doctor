# Prueba de verdad: averia un XAMPP recién instalado, lo repara y lo deshace.
# CAMBIA el XAMPP que se le pase: solo para una máquina de pruebas (la usa la CI).
param([Parameter(Mandatory)][string]$Xampp)

$guion = Join-Path $PSScriptRoot '..\herramientas\xampp-doctor.ps1'
$script:fallos = 0
function Probar([string]$Que, [bool]$Bien) {
  if ($Bien) { Write-Host "  [bien] $Que" } else { Write-Host "  [MAL]  $Que"; $script:fallos++ }
}
function Doctor([string]$Modo) {
  $r = & powershell -NoProfile -ExecutionPolicy Bypass -File $guion -Modo $Modo -Xampp $Xampp 2>&1 | Out-String
  Write-Host $r
  return $r
}
function Huella([string]$Ruta) { (Get-FileHash -LiteralPath $Ruta).Hash }

$ini = "$Xampp\php\php.ini"; $my = "$Xampp\mysql\bin\my.ini"
$t = [IO.File]::ReadAllText($ini)
$t = $t -replace '(?m)^extension_dir\s*=.*$', 'extension_dir="C:\no\existe\ext"' -replace '(?m)^extension=mysqli', ';extension=mysqli'
[IO.File]::WriteAllText($ini, $t)
$averiado = Huella $ini

Write-Host '=== 1. Diagnóstico: ve las averías y no toca nada ==='
$d = Doctor 'diagnostico'
Probar 've la carpeta de extensiones mal puesta' ($d -match 'extension_dir apunta a una carpeta que no existe')
Probar 'avisa de PHP2Shell' ($d -match 'PHP2Shell')
Probar 'no ha cambiado php.ini' ((Huella $ini) -eq $averiado)

Write-Host '=== 2. Reparación ==='
$r = Doctor 'reparar'
Probar 'acaba en TODO BIEN' ($r -match 'TODO BIEN')
# XAMPP usa rutas sin letra de unidad (\xampp\...): hay que estar en la suya
Push-Location $Xampp
$m = & "$Xampp\php\php.exe" -c $ini -m 2>&1 | Out-String
Pop-Location
Probar 'PHP vuelve a cargar mysqli' ($m -match '(?m)^mysqli\s*$')
Probar 'sin avisos ni extensiones repetidas' ($m -notmatch 'Warning')
if ($script:fallos) { Write-Host ($m.Substring(0, [Math]::Min(1500, $m.Length))) }

Write-Host '=== 3. La web y phpMyAdmin contestan de verdad ==='
$puerto = [regex]::Match([IO.File]::ReadAllText("$Xampp\apache\conf\httpd.conf"), '(?m)^Listen (?:\S+:)?(\d+)').Groups[1].Value
$a = Start-Process "$Xampp\apache\bin\httpd.exe" -WorkingDirectory $Xampp -PassThru -WindowStyle Hidden
# Con la salida a un archivo: sin ella, MariaDB escribe su log dentro de multi-master.info y a veces se cierra
$b = Start-Process "$Xampp\mysql\bin\mysqld.exe" -ArgumentList "--defaults-file=`"$my`"", '--standalone' -WorkingDirectory $Xampp -PassThru -WindowStyle Hidden -RedirectStandardOutput "$env:TEMP\my.out" -RedirectStandardError "$env:TEMP\my.err"
$pagina = ''
foreach ($i in 1..20) {
  Start-Sleep 2
  try { $pagina = (Invoke-WebRequest "http://127.0.0.1:$puerto/phpmyadmin/" -UseBasicParsing -TimeoutSec 20).Content; if ($pagina -match 'information_schema|server_databases') { break } } catch { $pagina = "$_" }
}
$entra = $pagina -match 'information_schema|server_databases'
Probar "phpMyAdmin entra en MySQL (puerto $puerto)" $entra
if (-not $entra) {
  Write-Host "    vueltas: $i; httpd cerrado: $($a.HasExited); mysqld cerrado: $($b.HasExited)"
  Write-Host "    página: $(($pagina -replace '<[^>]+>', ' ' -replace '\s+', ' ').Trim() -replace '^(.{600}).*$', '$1')"
  Get-Content "$Xampp\mysql\data\mysql_error.log", "$Xampp\apache\logs\error.log" -Tail 12 -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "    $_" }
}
& "$Xampp\mysql\bin\mysqladmin.exe" "--defaults-file=$my" -u root shutdown 2>&1 | Out-Null
Get-Process httpd -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$Xampp\*" } | Stop-Process -Force
$b.WaitForExit(30000) | Out-Null

Write-Host '=== 4. Otra reparación no encuentra nada que cambiar ==='
$antes = Huella $ini
$r2 = Doctor 'reparar'
Probar 'sigue en TODO BIEN' ($r2 -match 'TODO BIEN')
Probar 'no vuelve a tocar php.ini' ((Huella $ini) -eq $antes)

Write-Host '=== 5. Deshacer la primera reparación ==='
$copia = (Get-ChildItem "$Xampp\_copias_reparacion" -Directory | Sort-Object Name | Select-Object -First 1).Name
# Algo que ha dejado otro en la carpeta de copias, para que se escriba en Windows con permisos de administrador
$colado = "$env:windir\Temp\colado.txt"
$trampa = "$Xampp\_copias_reparacion\$copia\" + ($colado -replace ':', '')
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $trampa) | Out-Null
Set-Content -LiteralPath $trampa -Value 'x'
$u = 'S' | & powershell -NoProfile -ExecutionPolicy Bypass -File $guion -Modo deshacer -Copia $copia -Xampp $Xampp 2>&1 | Out-String
Write-Host $u
Probar 'php.ini vuelve a estar exactamente como antes de reparar' ((Huella $ini) -eq $averiado)

Probar 'no escribe en Windows lo que otro haya dejado en las copias' (-not (Test-Path -LiteralPath $colado))

Write-Host ''
Write-Host "Fallos: $script:fallos"
exit $script:fallos

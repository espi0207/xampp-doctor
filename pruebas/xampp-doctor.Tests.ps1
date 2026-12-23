# Pruebas de las piezas que leen y cambian la configuración (Pester 5).
# No hace falta XAMPP: se cargan las funciones y los arreglos sin ejecutar el programa,
# y trabajan sobre un XAMPP de mentira en una carpeta temporal.

BeforeAll {
  $guion = Join-Path $PSScriptRoot '..\herramientas\xampp-doctor.ps1'
  $arbol = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $guion).Path, [ref]$null, [ref]$null)
  $piezas = $arbol.EndBlock.Statements | Where-Object {
    $_ -is [System.Management.Automation.Language.FunctionDefinitionAst] -or
    ($_ -is [System.Management.Automation.Language.AssignmentStatementAst] -and $_.Left.Extent.Text -match '^\$(Arreglo\w+|ClavesRutaMy|Latin1|CodigosDll)$')
  }
  . ([scriptblock]::Create(($piezas | ForEach-Object { $_.Extent.Text }) -join "`n"))

  $X = Join-Path $TestDrive 'xampp'
  $ApDir = "$X\apache"; $PhpDir = "$X\php"; $MyDir = "$X\mysql"
  $PhpIni = "$PhpDir\php.ini"; $MyIni = "$MyDir\bin\my.ini"; $PropIni = "$X\properties.ini"
  $PmaConf = "$X\phpMyAdmin\config.inc.php"; $CtrlIni = "$X\xampp-control.ini"
  $DirCopias = "$X\_copias_reparacion\prueba"
  $Informe = Join-Path $TestDrive 'informe.txt'
  foreach ($d in "$ApDir\conf\extra", $PhpDir, "$MyDir\bin", "$X\phpMyAdmin") { New-Item -ItemType Directory -Force -Path $d | Out-Null }

  function Poner([string]$Ruta, [string]$Texto) { [IO.File]::WriteAllText($Ruta, $Texto, $Latin1) }
}

Describe 'Archivos .ini' {
  BeforeAll { $ini = "[client]`r`nport=3306`r`n`r`n[mysqld]`r`n# port=9999`r`nport = 3307 # el del aula`r`ndatadir=`"C:/xampp/mysql/data`"`r`nskip-networking`r`n" }

  It 'lee cada valor de su sección, sin comentarios ni comillas' {
    Ini-Valor $ini 'client' 'port' | Should -Be '3306'
    Ini-Valor $ini 'mysqld' 'port' | Should -Be '3307'
    Ini-Valor $ini 'mysqld' 'datadir' | Should -Be 'C:/xampp/mysql/data'
    Ini-Valor $ini 'mysqld' 'socket' | Should -BeNullOrEmpty
  }
  It 'trata igual los guiones y los guiones bajos' {
    Ini-Tiene $ini 'mysqld' 'skip_networking' | Should -BeTrue
    Ini-Tiene $ini 'client' 'skip_networking' | Should -BeFalse
  }
  It 'cambia solo la clave de esa sección' {
    $n = Ini-Poner $ini 'mysqld' 'port' '3310'
    Ini-Valor $n 'mysqld' 'port' | Should -Be '3310'
    Ini-Valor $n 'client' 'port' | Should -Be '3306'
    $n | Should -Match '# port=9999'
  }
  It 'añade la clave en su sección y crea la sección si no está' {
    $n = Ini-Poner $ini 'client' 'socket' 'x'
    Ini-Valor $n 'client' 'socket' | Should -Be 'x'
    Ini-Valor $n 'mysqld' 'socket' | Should -BeNullOrEmpty
    Ini-Valor (Ini-Poner $ini 'ServicePorts' 'MySQL' '3307') 'ServicePorts' 'MySQL' | Should -Be '3307'
  }
}

Describe 'Rutas' {
  It 'compara rutas sin mirar mayúsculas, barras ni comillas' {
    Misma-Ruta '"C:/XAMPP/htdocs/"' 'c:\xampp\htdocs' | Should -BeTrue
    Misma-Ruta 'C:\xampp' 'D:\xampp' | Should -BeFalse
    Misma-Ruta '\xampp' 'D:\xampp' | Should -BeTrue
  }
  It 'saca el programa de un servicio' {
    Exe-De-Servicio '"C:\Mi XAMPP\mysql\bin\mysqld.exe" --defaults-file=x mysql' | Should -Be 'C:\Mi XAMPP\mysql\bin\mysqld.exe'
    Exe-De-Servicio 'C:\xampp\apache\bin\httpd.exe -k runservice' | Should -Be 'C:\xampp\apache\bin\httpd.exe'
  }
  It 'sabe si algo está dentro de una carpeta, sin confundir xampp con xampp2' {
    Bajo 'C:\xampp\mysql' 'C:\xampp' | Should -BeTrue
    Bajo 'C:\xampp2\mysql' 'C:\xampp' | Should -BeFalse
  }
}

Describe 'Puertos de Apache' {
  It 'lee los Listen, también con dirección, y no los comentados' {
    @(Puertos-Listen "#Listen 12.34.56.78:81`r`nListen 80`r`nListen [::]:8080`r`nListen 0.0.0.0:443 https`r`nListen 80") | Should -Be @(80, 8080, 443)
  }
  It 'cambia el 80 sin tocar el 8080 y guarda copia' {
    $f = "$ApDir\conf\httpd.conf"
    $antes = "Listen 80`r`nListen 8080`r`nServerName localhost:80`r`n<VirtualHost *:80>`r`n</VirtualHost>`r`n# puerto 80`r`n"
    Poner $f $antes
    Poner $CtrlIni "[ServicePorts]`r`nApache=80`r`n"
    function Puerto-Libre { 8081 }
    & $ArregloPuertoApache @{ Puerto = 80; Candidatos = @(8081); Archivos = @($f); ClaveCtrl = 'Apache' }
    Leer $f | Should -Be "Listen 8081`r`nListen 8080`r`nServerName localhost:8081`r`n<VirtualHost *:8081>`r`n</VirtualHost>`r`n# puerto 80`r`n"
    Leer "$DirCopias\apache\conf\httpd.conf" | Should -Be $antes
    Ini-Valor (Leer $CtrlIni) 'ServicePorts' 'Apache' | Should -Be '8081'
  }
}

Describe 'Extensiones de PHP' {
  It 'no activa la copia comentada si ya hay una activa' {
    Poner $PhpIni "[PHP]`r`nextension=openssl`r`n;extension=openssl`r`n"
    & $ArregloExtensiones @{ Faltan = @('openssl') }
    Leer $PhpIni | Should -Be "[PHP]`r`nextension=openssl`r`n;extension=openssl`r`n"
  }
  It 'si está comentada dos veces, activa solo una' {
    Poner $PhpIni "[PHP]`r`n;extension=mysqli`r`n;extension=mysqli`r`n"
    & $ArregloExtensiones @{ Faltan = @('mysqli') }
    Leer $PhpIni | Should -Be "[PHP]`r`nextension=mysqli`r`n;extension=mysqli`r`n"
  }
  It 'si no está, la añade' {
    Poner $PhpIni "[PHP]`r`nx=1`r`n"
    & $ArregloExtensiones @{ Faltan = @('mbstring') }
    ([regex]::Matches((Leer $PhpIni), '(?m)^extension=mbstring\r?$')).Count | Should -Be 1
  }
  It 'quita las repetidas sin tocar las que se parecen' {
    Poner $PhpIni "extension=mysqli`r`nextension=pdo_mysql`r`nextension=php_mysqli.dll`r`n;extension=mysqli`r`nextension=mysqli`r`n"
    & $ArregloExtDobles @{ Ext = @('mysqli') }
    Leer $PhpIni | Should -Be "extension=mysqli`r`nextension=pdo_mysql`r`n;extension=php_mysqli.dll`r`n;extension=mysqli`r`n;extension=mysqli`r`n"
  }
  It 'corrige extension_dir sin estropear los saltos de línea' {
    Poner $PhpIni "a=1`r`nextension_dir=`"C:\no\existe`"`r`nb=2`r`n"
    & $ArregloExtDir @{}
    Leer $PhpIni | Should -Be "a=1`r`nextension_dir=`"$PhpDir\ext`"`r`nb=2`r`n"
  }
}

Describe 'PHP2Shell' {
  It 'marca <v>' -ForEach @(@{ v = 'PHP 8.2.12 (cli) (built: Oct 24 2023) (ZTS Visual C++ 2019 x64)' }, @{ v = 'PHP 8.2.34' }, @{ v = 'PHP 8.5.11' }, @{ v = 'PHP 8.1.33' }, @{ v = 'PHP 7.4.33' }) {
    Php-Sin-Parche $v | Should -BeTrue
  }
  It 'no marca <v>' -ForEach @(@{ v = 'PHP 8.2.35' }, @{ v = 'PHP 8.2.37' }, @{ v = 'PHP 8.3.36' }, @{ v = 'PHP 8.4.27' }, @{ v = 'PHP 8.5.12' }, @{ v = 'PHP 8.6.0' }, @{ v = 'PHP 9.0.0' }, @{ v = 'no se lee' }, @{ v = '' }) {
    Php-Sin-Parche $v | Should -BeFalse
  }
  It 'sabe si Apache contesta solo a este PC' {
    Solo-Este-Pc "#Listen 80`r`nListen 127.0.0.1:80`r`nListen [::1]:443 https`r`n" | Should -BeTrue
    Solo-Este-Pc "Listen 127.0.0.1:80`r`nListen 443`r`n" | Should -BeFalse
    Solo-Este-Pc "Listen 0.0.0.0:80`r`n" | Should -BeFalse
    Solo-Este-Pc '' | Should -BeFalse
  }
}

Describe 'phpMyAdmin' {
  It 'cambia el puerto si está y lo añade tras el host si no' {
    Poner $PmaConf "<?php`r`n`$cfg['Servers'][`$i]['host'] = '127.0.0.1';`r`n`$cfg['Servers'][`$i]['password'] = 'a`$1b';`r`n"
    Pma-Poner 'port' '3307'
    Pma-Valor (Leer $PmaConf) 'port' | Should -Be '3307'
    Pma-Poner 'port' '3308'
    Pma-Valor (Leer $PmaConf) 'port' | Should -Be '3308'
    ([regex]::Matches((Leer $PmaConf), "\['port'\]")).Count | Should -Be 1
    Pma-Valor (Leer $PmaConf) 'password' | Should -Be 'a$1b'
  }
}

Describe 'XAMPP movido de sitio' {
  It 'cambia la ruta vieja con las dos barras, sin tocar otras que empiezan igual' {
    Poner $PhpIni "extension_dir=`"C:\viejo\xampp\php\ext`"`r`ninclude_path=C:/viejo/xampp/php/PEAR`r`notra=C:\viejo\xampp2\x`r`n"
    & $ArregloReubicar @{ Viejo = 'C:\viejo\xampp\' }
    $t = Leer $PhpIni
    $t | Should -Match ([regex]::Escape("$X\php\ext"))
    $t | Should -Match ([regex]::Escape((($X -replace '\\', '/') + '/php/PEAR')))
    $t | Should -Match ([regex]::Escape('C:\viejo\xampp2\x'))
  }
}

Describe 'Guardar y copiar' {
  It 'la copia es la primera versión aunque se cambie dos veces, y conserva los acentos' {
    $f = "$X\properties.ini"
    Poner $f "nombre=Aula Año`r`n"
    Guardar $f "uno`r`n"
    Guardar $f "dos`r`n"
    Leer $f | Should -Be "dos`r`n"
    Leer "$DirCopias\properties.ini" | Should -Be "nombre=Aula Año`r`n"
  }
  It 'escribe también en archivos de solo lectura' {
    $f = "$X\solo.ini"
    Poner $f 'a'; (Get-Item $f).IsReadOnly = $true
    Guardar $f 'b'
    Leer $f | Should -Be 'b'
  }
}

Describe 'Deshacer' {
  It 'devuelve a su sitio lo de XAMPP y el hosts de Windows' {
    Destino-De-Copia 'apache\conf\httpd.conf' | Should -Be "$X\apache\conf\httpd.conf"
    $hosts = "$env:windir\System32\drivers\etc\hosts"
    Destino-De-Copia ($hosts -replace ':', '') | Should -Be $hosts
  }
  It 'no toca nada más de fuera: <r>' -ForEach @(@{ r = 'C\Windows\System32\utilman.exe' }, @{ r = 'C\Windows\System32\drivers\etc\hosts.exe' }, @{ r = 'D\otra\cosa.txt' }) {
    Destino-De-Copia $r | Should -BeNullOrEmpty
  }
}

Describe 'Ejecutar programas' {
  It 'devuelve el código y la salida, y respeta los espacios' {
    $r = Ejecutar 'cmd.exe' @('/c', 'echo hola& exit 3')
    $r.Codigo | Should -Be 3
    $r.Salida | Should -Match 'hola'
  }
  It 'no se cuelga: pasado el tiempo, lo cierra' {
    $t = Get-Date
    (Ejecutar 'ping.exe' @('-n', '30', '127.0.0.1') -Segundos 2).Codigo | Should -Be -2
    ((Get-Date) - $t).TotalSeconds | Should -BeLessThan 15
  }
  It 'avisa si el programa no existe' { (Ejecutar 'no-existe-xd.exe').Codigo | Should -Be -1 }
}

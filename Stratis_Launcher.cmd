@echo off
set "PATH=%ProgramFiles%\Docker\Docker\resources\bin;%PATH%"

rem Start Docker Desktop if it isn't running, and wait until it's ready
docker info >nul 2>&1
if not errorlevel 1 goto :docker_ready
start "" "%ProgramFiles%\Docker\Docker\Docker Desktop.exe"
:wait_docker
timeout /t 2 /nobreak >nul
docker info >nul 2>&1
if errorlevel 1 goto :wait_docker
:docker_ready

rem Start the container
docker start stratis-investment-app

rem Wait until the app responds, then open it
:wait_app
curl -s -o nul http://localhost:3838
if errorlevel 1 (
    timeout /t 1 /nobreak >nul
    goto :wait_app
)
start "" http://localhost:3838/investment-dashboard/

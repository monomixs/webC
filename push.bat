@echo off
cd /d "%~dp0"
if not exist .git git init
git add -A
git commit -m "Update webC"
git branch -M main
git remote get-url origin >nul 2>&1 || git remote add origin https://github.com/monomixs/webC.git
git ls-remote --exit-code --heads origin main >nul 2>&1 && git pull --rebase -X theirs origin main
git push -u origin main
pause

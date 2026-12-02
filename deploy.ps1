# Full deployment: builds and deploys all backend resources via AWS SAM, then
# builds the React frontend and publishes it to S3 + CloudFront.
# Windows PowerShell equivalent of deploy.sh.
#
# Usage: .\deploy.ps1 [-StackName <name>] [-Region <region>]
#   If script execution is blocked, run:
#   powershell -ExecutionPolicy Bypass -File .\deploy.ps1
param(
    [string]$StackName = "uottextract",
    [string]$Region = "us-west-2"
)

$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

function Invoke-Native {
    # Runs a native command, streams its output, and stops on a non-zero exit code.
    param([string]$Exe, [string[]]$Arguments)
    & $Exe @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "$Exe $($Arguments -join ' ') failed with exit code $LASTEXITCODE"
    }
}

function Get-StackOutput {
    param([string]$Key)
    $value = & aws cloudformation describe-stacks --stack-name $StackName --region $Region `
        --query "Stacks[0].Outputs[?OutputKey=='$Key'].OutputValue" --output text
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to read stack output $Key"
    }
    return ("$value").Trim()
}

Write-Host "==> Building and deploying backend stack '$StackName' in $Region"
Invoke-Native "sam" @("build")
Invoke-Native "sam" @(
    "deploy",
    "--stack-name", $StackName,
    "--region", $Region,
    "--capabilities", "CAPABILITY_IAM",
    "--resolve-image-repos",
    "--resolve-s3",
    "--no-confirm-changeset",
    "--no-fail-on-empty-changeset"
)

Write-Host "==> Generating frontend config (src/aws-exports.js)"
& (Join-Path $PSScriptRoot "generate_config.ps1") -StackName $StackName -Region $Region

Write-Host "==> Building frontend"
Invoke-Native "npm" @("ci")
Invoke-Native "npm" @("run", "build")

Write-Host "==> Publishing frontend to S3"
$HostingBucket = Get-StackOutput "HostingBucketName"
$DistributionId = Get-StackOutput "CloudFrontDistributionId"
$CloudFrontDomain = Get-StackOutput "CloudFrontDomainName"

Invoke-Native "aws" @("s3", "sync", "build/", "s3://$HostingBucket/", "--delete")

Write-Host "==> Invalidating CloudFront cache"
Invoke-Native "aws" @("cloudfront", "create-invalidation", "--distribution-id", $DistributionId, "--paths", "/*", "--output", "none")

Write-Host ""
Write-Host "Deployment complete."
Write-Host "App URL: https://$CloudFrontDomain"

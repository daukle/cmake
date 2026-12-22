mkdir -p ../daukle-leftover build/daukle/cmake
echo left > ../daukle-leftover/file.txt
leftover=$(cd ../daukle-leftover && { pwd -W 2>/dev/null || pwd; })
printf '%s' "$leftover" > build/daukle/cmake/clean-copy.txt

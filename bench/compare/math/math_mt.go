//go:build ignore

package main

import (
	"fmt"
	"os"
	"runtime"
	"strconv"
	"sync"
	"sync/atomic"
)

const (
	fibSeqCutoff int64 = 25
	gcdChunk     int64 = 1
)

func isPrime(n int64) int64 {
	if n < 2 {
		return 0
	}
	if n == 2 {
		return 1
	}
	if n%2 == 0 {
		return 0
	}
	var d int64 = 3
	for d*d <= n {
		if n%d == 0 {
			return 0
		}
		d += 2
	}
	return 1
}

func parallelSum(start, endIncl, chunk int64, fn func(lo, hi int64) int64) int64 {
	workers := runtime.NumCPU()
	var next atomic.Int64
	next.Store(start)
	var total atomic.Int64
	var wg sync.WaitGroup
	wg.Add(workers)
	for w := 0; w < workers; w++ {
		go func() {
			defer wg.Done()
			var local int64
			for {
				lo := next.Add(chunk) - chunk
				if lo > endIncl {
					break
				}
				hi := lo + chunk - 1
				if hi > endIncl {
					hi = endIncl
				}
				local += fn(lo, hi)
			}
			total.Add(local)
		}()
	}
	wg.Wait()
	return total.Load()
}

func benchPrimes(limit int64) int64 {
	return parallelSum(2, limit, 1024, func(lo, hi int64) int64 {
		var sum int64
		for n := lo; n <= hi; n++ {
			sum += isPrime(n)
		}
		return sum
	})
}

func fibSeq(n int64) int64 {
	if n <= 1 {
		return n
	}
	return fibSeq(n-1) + fibSeq(n-2)
}

func fibPar(n int64) int64 {
	if n <= fibSeqCutoff {
		return fibSeq(n)
	}
	var a int64
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		a = fibPar(n - 1)
	}()
	b := fibPar(n - 2)
	wg.Wait()
	return a + b
}

func collatzSteps(start int64) int64 {
	n := start
	var steps int64
	for n > 1 {
		if n%2 == 0 {
			n /= 2
		} else {
			n = 3*n + 1
		}
		steps++
	}
	return steps
}

func benchCollatz(limit int64) int64 {
	return parallelSum(1, limit, 1024, func(lo, hi int64) int64 {
		var sum int64
		for i := lo; i <= hi; i++ {
			sum += collatzSteps(i)
		}
		return sum
	})
}

func gcd(a, b int64) int64 {
	for b != 0 {
		a, b = b, a%b
	}
	return a
}

func benchGcd(n int64) int64 {
	return parallelSum(1, n, gcdChunk, func(lo, hi int64) int64 {
		var sum int64
		for i := lo; i <= hi; i++ {
			for j := int64(1); j <= n; j++ {
				sum += gcd(i, j)
			}
		}
		return sum
	})
}

func modPow(baseIn, expIn, modVal int64) int64 {
	var result int64 = 1
	base := baseIn % modVal
	exp := expIn
	for exp > 0 {
		if exp%2 == 1 {
			result = (result * base) % modVal
		}
		base = (base * base) % modVal
		exp /= 2
	}
	return result
}

func benchModPow(count int64) int64 {
	const modVal int64 = 1000000007
	return parallelSum(1, count, 2048, func(lo, hi int64) int64 {
		var sum int64
		for i := lo; i <= hi; i++ {
			sum = (sum + modPow(i+2, i+10, modVal)) % modVal
		}
		return sum
	}) % modVal
}

func parseArg(idx int, fallback int64) int64 {
	if len(os.Args) <= idx {
		return fallback
	}
	v, err := strconv.ParseInt(os.Args[idx], 10, 64)
	if err != nil {
		return fallback
	}
	return v
}

func main() {
	primesLimit := parseArg(1, 200000)
	fibN := parseArg(2, 34)
	collatzLimit := parseArg(3, 200000)
	gcdN := parseArg(4, 600)
	modPowCount := parseArg(5, 300000)

	r1 := benchPrimes(primesLimit)
	r2 := fibPar(fibN)
	r3 := benchCollatz(collatzLimit)
	r4 := benchGcd(gcdN)
	r5 := benchModPow(modPowCount)

	fmt.Printf("primes(%d): %d\n", primesLimit, r1)
	fmt.Printf("fib(%d): %d\n", fibN, r2)
	fmt.Printf("collatz(%d): %d\n", collatzLimit, r3)
	fmt.Printf("gcd_sum(%d): %d\n", gcdN, r4)
	fmt.Printf("mod_pow(%d): %d\n", modPowCount, r5)
	fmt.Printf("checksum: %d\n", r1+r2+r3+r4+r5)
}

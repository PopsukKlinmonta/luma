package main

import (
	"fmt"
	"runtime"
	"sync"
	"sync/atomic"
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

func parallelSum(start, endIncl, chunk int64, fn func(int64) int64) int64 {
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
				for x := lo; x <= hi; x++ {
					local += fn(x)
				}
			}
			total.Add(local)
		}()
	}
	wg.Wait()
	return total.Load()
}

func benchPrimes(limit int64) int64 {
	return parallelSum(2, limit, 1024, isPrime)
}

func fibSeq(n int64) int64 {
	if n <= 1 {
		return n
	}
	return fibSeq(n-1) + fibSeq(n-2)
}

func fibPar(n int64, depth int) int64 {
	if n <= 22 || depth == 0 {
		return fibSeq(n)
	}
	var a int64
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		a = fibPar(n-1, depth-1)
	}()
	b := fibPar(n-2, depth-1)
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
	return parallelSum(1, limit, 1024, collatzSteps)
}

func gcd(a, b int64) int64 {
	for b != 0 {
		a, b = b, a%b
	}
	return a
}

func benchGcd(n int64) int64 {
	workers := runtime.NumCPU()
	var next atomic.Int64
	next.Store(1)
	var total atomic.Int64
	var wg sync.WaitGroup
	wg.Add(workers)
	for w := 0; w < workers; w++ {
		go func() {
			defer wg.Done()
			var local int64
			for {
				i := next.Add(1) - 1
				if i > n {
					break
				}
				for j := int64(1); j <= n; j++ {
					local += gcd(i, j)
				}
			}
			total.Add(local)
		}()
	}
	wg.Wait()
	return total.Load()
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
	workers := runtime.NumCPU()
	var next atomic.Int64
	next.Store(1)
	var total atomic.Int64
	var wg sync.WaitGroup
	wg.Add(workers)
	for w := 0; w < workers; w++ {
		go func() {
			defer wg.Done()
			var local int64
			for {
				lo := next.Add(2048) - 2048
				if lo > count {
					break
				}
				hi := lo + 2047
				if hi > count {
					hi = count
				}
				for i := lo; i <= hi; i++ {
					local = (local + modPow(i+2, i+10, modVal)) % modVal
				}
			}
			total.Add(local)
		}()
	}
	wg.Wait()
	return total.Load() % modVal
}

func main() {
	r1 := benchPrimes(200000)
	r2 := fibPar(34, 5)
	r3 := benchCollatz(200000)
	r4 := benchGcd(600)
	r5 := benchModPow(300000)

	fmt.Printf("primes(200000): %d\n", r1)
	fmt.Printf("fib(34): %d\n", r2)
	fmt.Printf("collatz(200000): %d\n", r3)
	fmt.Printf("gcd_sum(600): %d\n", r4)
	fmt.Printf("mod_pow(300000): %d\n", r5)
	fmt.Printf("checksum: %d\n", r1+r2+r3+r4+r5)
}

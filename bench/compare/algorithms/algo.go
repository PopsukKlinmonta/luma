package main

import "fmt"

func sieveRound(comp []uint8, limit int64) int64 {
	for i := int64(0); i <= limit; i++ {
		comp[i] = 0
	}
	for p := int64(2); p*p <= limit; p++ {
		if comp[p] == 0 {
			for m := p * p; m <= limit; m += p {
				comp[m] = 1
			}
		}
	}
	var count int64
	for i := int64(2); i <= limit; i++ {
		if comp[i] == 0 {
			count++
		}
	}
	return count
}

func benchSieve(rounds int64) int64 {
	comp := make([]uint8, 60001)
	var total int64
	for r := int64(0); r < rounds; r++ {
		total += sieveRound(comp, 60000)
	}
	return total
}

func bsearch(xs []int64, target int64) int64 {
	lo := int64(0)
	hi := int64(len(xs)) - 1
	for lo <= hi {
		mid := lo + (hi-lo)/2
		v := xs[mid]
		if v == target {
			return mid
		}
		if v < target {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return -1
}

func benchBsearch(queries int64) int64 {
	sorted := make([]int64, 16384)
	for i := int64(0); i < 16384; i++ {
		sorted[i] = i*3 + 7
	}
	seed := int64(987654321)
	var sumIdx int64
	for q := int64(0); q < queries; q++ {
		seed = (seed*1103515245 + 12345) & 0x7FFFFFFF
		target := seed % 50000
		idx := bsearch(sorted, target)
		if idx >= 0 {
			sumIdx += idx
		}
	}
	return sumIdx
}

func benchSplitMix(iters int64) int64 {
	var state uint64 = 0x123456789ABCDEF0
	var acc uint64
	for i := int64(0); i < iters; i++ {
		state += 0x9E3779B97F4A7C15
		z := state
		z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9
		z = (z ^ (z >> 27)) * 0x94D049BB133111EB
		z = z ^ (z >> 31)
		acc ^= z
	}
	return int64(acc & 0x7FFFFFFF)
}

func matmulOnce(a, b, c []int64) int64 {
	const n = int64(64)
	const totalCells = n * n
	for idx := int64(0); idx < totalCells; idx++ {
		c[idx] = 0
	}
	for i := int64(0); i < n; i++ {
		rowOff := i * n
		for k := int64(0); k < n; k++ {
			aik := a[rowOff+k]
			bOff := k * n
			for j := int64(0); j < n; j++ {
				c[rowOff+j] += aik * b[bOff+j]
			}
		}
	}
	var trace int64
	for i := int64(0); i < n; i++ {
		trace += c[i*n+i]
	}
	return (trace + c[0] + c[totalCells-1]) & 0x7FFFFFFF
}

func benchMatmul(rounds int64) int64 {
	const n = int64(64)
	a := make([]int64, 4096)
	b := make([]int64, 4096)
	c := make([]int64, 4096)
	for i := int64(0); i < n; i++ {
		for j := int64(0); j < n; j++ {
			a[i*n+j] = ((i*7 + j*13 + 5) % 97) - 48
			b[i*n+j] = ((i*11 + j*3 + 17) % 89) - 44
		}
	}
	var total int64
	for r := int64(0); r < rounds; r++ {
		total = (total + matmulOnce(a, b, c)) & 0x7FFFFFFF
		a[r] += 1
	}
	return total
}

func main() {
	r1 := benchSieve(20)
	r2 := benchBsearch(400000)
	r3 := benchSplitMix(4000000)
	r4 := benchMatmul(6)
	checksum := (r1 + r2 + r3 + r4) & 0x7FFFFFFF

	fmt.Printf("sieve(20x60k): %d\n", r1)
	fmt.Printf("bsearch(400k): %d\n", r2)
	fmt.Printf("splitmix(4M): %d\n", r3)
	fmt.Printf("matmul(6x64x64): %d\n", r4)
	fmt.Printf("checksum: %d\n", checksum)
}

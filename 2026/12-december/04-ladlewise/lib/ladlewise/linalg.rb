# frozen_string_literal: true

module Ladlewise
  # The little dense linear algebra the solvers need, on plain Ruby arrays.
  module Linalg
    module_function

    # LU factorisation with partial pivoting (Doolittle, in place on a copy).
    # Returns [lu, piv]. Raises on a singular matrix.
    def lu(a)
      n = a.length
      m = a.map(&:dup)
      piv = (0...n).to_a
      n.times do |k|
        p = (k...n).max_by { |i| m[i][k].abs }
        raise ZeroDivisionError, 'singular matrix' if m[p][k].abs < 1e-300

        if p != k
          m[k], m[p] = m[p], m[k]
          piv[k], piv[p] = piv[p], piv[k]
        end
        pivot = m[k][k]
        rowk = m[k]
        ((k + 1)...n).each do |i|
          row = m[i]
          f = row[k] / pivot
          next if f.zero?

          row[k] = f
          ((k + 1)...n).each { |j| row[j] -= f * rowk[j] }
        end
      end
      [m, piv]
    end

    def lu_solve(fact, b)
      m, piv = fact
      n = m.length
      x = Array.new(n) { |i| b[piv[i]] }
      n.times do |i|
        row = m[i]
        s = x[i]
        i.times { |j| s -= row[j] * x[j] }
        x[i] = s
      end
      (n - 1).downto(0) do |i|
        row = m[i]
        s = x[i]
        ((i + 1)...n).each { |j| s -= row[j] * x[j] }
        x[i] = s / row[i]
      end
      x
    end

    def solve(a, b)
      lu_solve(lu(a), b)
    end

    # Cyclic Jacobi eigenvalue method for a symmetric matrix.
    # Returns [eigenvalues, eigenvectors as columns of v].
    def jacobi_eigen(a, sweeps: 60, tol: 1e-14)
      n = a.length
      m = a.map(&:dup)
      v = Array.new(n) { |i| Array.new(n) { |j| i == j ? 1.0 : 0.0 } }
      sweeps.times do
        off = 0.0
        n.times { |i| ((i + 1)...n).each { |j| off += m[i][j]**2 } }
        break if off < tol * tol

        n.times do |p|
          ((p + 1)...n).each do |q|
            next if m[p][q].abs < 1e-300

            theta = (m[q][q] - m[p][p]) / (2.0 * m[p][q])
            t = (theta >= 0 ? 1.0 : -1.0) / (theta.abs + Math.sqrt(theta * theta + 1.0))
            c = 1.0 / Math.sqrt(t * t + 1.0)
            s = t * c
            n.times do |k|
              mkp = m[k][p]
              mkq = m[k][q]
              m[k][p] = c * mkp - s * mkq
              m[k][q] = s * mkp + c * mkq
            end
            n.times do |k|
              mpk = m[p][k]
              mqk = m[q][k]
              m[p][k] = c * mpk - s * mqk
              m[q][k] = s * mpk + c * mqk
            end
            n.times do |k|
              vkp = v[k][p]
              vkq = v[k][q]
              v[k][p] = c * vkp - s * vkq
              v[k][q] = s * vkp + c * vkq
            end
          end
        end
      end
      [Array.new(n) { |i| m[i][i] }, v]
    end
  end
end

"""Cart transfers and restart against disposable PostgreSQL."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from isolated_pg import IsolatedPostgres

class CartIntegration(unittest.TestCase):
    def test_cart_lifecycle(self):
        with IsolatedPostgres() as db, tempfile.TemporaryDirectory(prefix="yonder-cart-") as directory:
            result = subprocess.run(["escript", str(Path(__file__).with_name("cart_integration.escript")), directory],
                env=db.env, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
            self.assertEqual(result.returncode, 0, result.stdout)
            self.assertIn("PASS cart live", result.stdout)

if __name__ == "__main__":
    unittest.main()

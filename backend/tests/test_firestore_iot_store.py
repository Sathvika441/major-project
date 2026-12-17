"""Firestore storage and ownership contract tests with isolated fake client objects."""
import unittest
from datetime import datetime, timezone
from unittest.mock import MagicMock, patch

from app import firestore_iot_store as store


class FirestoreContractTests(unittest.TestCase):
    def setUp(self):
        self.db = MagicMock()
        self.client_patch = patch.object(store, "_client", return_value=self.db)
        self.client_patch.start()
        self.addCleanup(self.client_patch.stop)

    def test_firebase_ready_when_client_exists(self):
        self.assertTrue(store.firebase_ready())

    def test_firebase_ready_when_credentials_fail(self):
        with patch.object(store, "_client", side_effect=RuntimeError("no credentials")):
            self.assertFalse(store.firebase_ready())

    def test_bearer_auth_missing_and_blank_rejected(self):
        for authorization in (None, "", "Basic abc", "Bearer ", "Bearer    "):
            with self.subTest(authorization=authorization):
                with self.assertRaises(ValueError):
                    store.verify_bearer_token(authorization)

    def test_bearer_auth_calls_firebase_verifier(self):
        with patch.object(store, "_app", object()), patch.object(store.auth, "verify_id_token", return_value={"uid": "owner"}) as verify:
            self.assertEqual(store.verify_bearer_token("Bearer abc")["uid"], "owner")
        self.assertEqual(verify.call_args.args[0], "abc")

    def test_missing_client_disallows_ownership(self):
        with patch.object(store, "_client", return_value=None):
            self.assertFalse(store.owns_device("owner", "device-1"))

    def test_missing_or_ambiguous_device_registration_disallows_ownership(self):
        with patch.object(store, "_device_docs", side_effect=[[], [MagicMock(), MagicMock()]]):
            self.assertFalse(store.owns_device("owner", "device-1"))
            self.assertFalse(store.owns_device("owner", "device-1"))

    def registered_device(self, uid="owner", active=True, path=None):
        doc = MagicMock()
        doc.reference.path = path or f"users/{uid}/farms/farm-1/devices/doc-1"
        doc.to_dict.return_value = {"isActive": active}
        return doc

    def test_valid_active_registration_and_farm_allows_owner(self):
        doc = self.registered_device()
        farm = self.db.collection.return_value.document.return_value.collection.return_value.document.return_value.get.return_value
        farm.exists = True
        farm.to_dict.return_value = {"isActive": True}
        with patch.object(store, "_device_docs", return_value=[doc]):
            self.assertTrue(store.owns_device("owner", "device-1"))

    def test_registration_disallows_different_user(self):
        with patch.object(store, "_device_docs", return_value=[self.registered_device(uid="other")]):
            self.assertFalse(store.owns_device("owner", "device-1"))

    def test_inactive_device_disallows_access(self):
        with patch.object(store, "_device_docs", return_value=[self.registered_device(active=False)]):
            self.assertFalse(store.owns_device("owner", "device-1"))

    def test_inactive_farm_disallows_access(self):
        farm = self.db.collection.return_value.document.return_value.collection.return_value.document.return_value.get.return_value
        farm.exists = True
        farm.to_dict.return_value = {"isActive": False}
        with patch.object(store, "_device_docs", return_value=[self.registered_device()]):
            self.assertFalse(store.owns_device("owner", "device-1"))

    def test_get_status_absent_and_present(self):
        snapshot = self.db.collection.return_value.document.return_value.get.return_value
        snapshot.exists = False
        self.assertIsNone(store.get_status("device-1"))
        snapshot.exists = True
        snapshot.to_dict.return_value = {"status": {"mode": "auto", "pump_on": False}}
        self.assertEqual(store.get_status("device-1"), {"mode": "auto", "pump_on": False})

    def test_latest_reading_absent_and_present(self):
        snapshot = self.db.collection.return_value.document.return_value.get.return_value
        snapshot.exists = False
        self.assertIsNone(store.get_latest_reading("device-1"))
        snapshot.exists = True
        snapshot.to_dict.return_value = {"latestReading": {"soil_moisture_percent": 32}}
        self.assertEqual(store.get_latest_reading("device-1")["soil_moisture_percent"], 32)

    def test_history_returns_chronological_order_and_count(self):
        row1, row2 = MagicMock(), MagicMock()
        row1.to_dict.return_value = {"sample": "new"}
        row2.to_dict.return_value = {"sample": "old"}
        query = self.db.collection.return_value.document.return_value.collection.return_value.order_by.return_value.limit.return_value
        query.stream.return_value = [row1, row2]
        data = store.get_history("device-1", 2)
        self.assertEqual(data["count"], 2)
        self.assertEqual(data["storage"], "firestore")
        self.assertEqual([r["sample"] for r in data["readings"]], ["old", "new"])

    def test_history_fails_cleanly_without_firestore(self):
        with patch.object(store, "_client", return_value=None):
            with self.assertRaisesRegex(RuntimeError, "not configured"):
                store.get_history("device-1")

    def test_unconfigured_persistence_is_noop(self):
        with patch.object(store, "_client", return_value=None):
            store.save_status("device-1", {"pump_on": False})
            store.save_reading({"device_id": "device-1"})

    def test_save_status_preserves_existing_farm_association(self):
        root = self.db.collection.return_value.document.return_value
        snapshot = root.get.return_value
        snapshot.to_dict.return_value = {
            "farmId": "farm-1", "userId": "owner",
            "status": {"farm_id": "farm-1", "pump_on": False},
        }
        with patch.object(store, "_device_docs", return_value=[]):
            store.save_status("device-1", {"farm_id": None, "pump_on": False})
        payload = root.set.call_args.args[0]
        self.assertEqual(payload["farmId"], "farm-1")
        self.assertEqual(payload["status"]["farm_id"], "farm-1")
        self.assertEqual(payload["userId"], "owner")
        self.assertFalse(payload["status"]["pump_on"])

    def test_save_reading_without_registration_does_not_assign_owner(self):
        root = self.db.collection.return_value.document.return_value
        with patch.object(store, "_device_docs", return_value=[]):
            store.save_reading({
                "device_id": "device-1", "farm_id": "unregistered-farm",
                "soil_moisture_percent": 50,
            })
        payload = root.set.call_args.args[0]
        self.assertNotIn("userId", payload)
        self.assertEqual(payload["farmId"], "unregistered-farm")
        root.collection.return_value.document.return_value.set.assert_called_once()

    def test_datetime_cleaner_normalizes_nested_values(self):
        value = datetime(2026, 12, 17, 12, 0, tzinfo=timezone.utc)
        cleaned = store._clean({"items": [value], "count": 1})
        self.assertEqual(cleaned["items"], ["2026-12-17T12:00:00+00:00"])
        self.assertEqual(cleaned["count"], 1)

    def test_date_parser_handles_z_and_invalid_text(self):
        self.assertEqual(
            store._as_datetime("2026-12-17T12:00:00Z").tzinfo,
            timezone.utc,
        )
        self.assertEqual(store._as_datetime("not a timestamp"), "not a timestamp")


if __name__ == "__main__":
    unittest.main()

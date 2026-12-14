"""Regression fixtures for Android DocumentsUI as seen on the API 35 runner."""
import unittest
from xml.etree import ElementTree as ET

from android_upgrade import document_target


class DocumentTargetTest(unittest.TestCase):
    def test_file_title_wins_over_audio_preview_and_unrelated_nodes(self):
        root = ET.fromstring("""
          <hierarchy>
            <node package="other.app" text="vmcheck.mp3" bounds="[0,0][30,30]" />
            <node package="com.google.android.documentsui" content-desc="vmcheck.mp3, audio"
                  bounds="[50,650][520,1270]" />
            <node package="com.google.android.documentsui" content-desc="Preview vmcheck.mp3"
                  resource-id="com.google.android.documentsui:id/preview_icon" bounds="[425,702][485,762]" />
            <node package="com.google.android.documentsui" text="vmcheck.mp3"
                  resource-id="android:id/title" bounds="[190,1150][410,1210]" />
          </hierarchy>""")
        self.assertEqual(document_target(root), ('300', '1180'))

    def test_preview_and_lookalikes_are_not_documents(self):
        root = ET.fromstring("""
          <hierarchy>
            <node package="com.android.documentsui" content-desc="Preview vmcheck.mp3" />
            <node package="com.android.documentsui" text="vmcheck.mp3.bak" />
            <node package="com.android.documentsui" content-desc="vmcheck.mp3" bounds="[15,15][75,75]" />
          </hierarchy>""")
        self.assertIsNone(document_target(root))

    def test_exact_filename_without_resource_id(self):
        root = ET.fromstring("""
          <node package="com.android.documentsui" text="vmcheck.mp3"
                bounds="[50,1150][550,1250]" />""")
        self.assertEqual(document_target(root), ('300', '1200'))


if __name__ == '__main__':
    unittest.main()

# Github Repository Automated Update

'''
The purpose of this script is to automate the process of updating my Github repository,
with the latest changes from the local files on my computer. This script will only update the repo
when there has been a change in the source code (local files on my computer)
'''

# Import the modules
import requests
import hashlib
import os
import datetime as dt

# Define a new class for this 
class GithubUpdate:

    # Define the __init__ method to initialize the attributes
    def __init__(self):

        # Define a bunch of variables required for Github configuration
        self.repo_owner = 'benpnaber'
        self.repo = 'Investment-Portfolio-Analytics-App-Pipeline'

        self.app_zip = os.getenv('ZIP_PATH')
        self.headers = {'Accept': 'application/vnd.github.v3+json'}
        token = os.getenv('GIT_TOKEN')
        if token:
            self.headers['Authorization'] = f'token {token}'
        self.version = None

        # Evaluate if the state file contains the latest date, and if not, set the a variable to false to indicate that the update has not been run today
        if not os.path.exists(os.getenv('STATE_FILE')) or open(os.getenv('STATE_FILE')).read().strip() != dt.datetime.now().strftime('%Y-%m-%d'):
            self.update_run_today = False
        else:
            self.update_run_today = True

    # Define a new function to run has_changed only ONCE per day with the use of a text file
    def run_daily(self):

        # Check if the state file exists, and if not, create it and run has_changed
        if self.update_run_today == False:

            # Open the file and write to the state file 
            with open(os.getenv('STATE_FILE'), 'w') as f:
                f.write(dt.datetime.now().strftime('%Y-%m-%d'))

            # Return the result of has_changed() to indicate if the update should be run  
            return self.has_changed()

    # Define a new function to get the hash of the local file 
    def get_local_hash(self):

        # Initialize the hashing object
        sha256 = hashlib.sha256()

        # Open the file as read binary (necessary for non-text files)
        if not os.path.exists(self.app_zip):
            return None # Return none if the file does not exist

        # Provide the corresponding else block
        else:
            with open(self.app_zip, 'rb') as f:
                for chunk in iter(lambda: f.read(8192), b''):
                    sha256.update(chunk)

            # Return the file hash value 
            return sha256.hexdigest()

    # Define a new function to hash the local zip file and release zip file and compare the values
    def get_remote_hash(self):

        # Define the URL of the repo and get the data from it 
        latest_url = f'https://api.github.com/repos/{self.repo_owner}/{self.repo}/releases/latest' # URL for releases from Github for this repo 
        response = requests.get(latest_url, headers = self.headers) # Gets all the data from that URL

        # Evaluate if the download actually worked 
        if response.status_code == 404:
            print('No existing release found — treating as first release.')
            return None
        elif response.status_code != 200:
            print(f'Failed to fetch latest release: {response.text}')
            return None

        # Convert the information to JSON 
        release_info = response.json() # Every github release contains an "asset" key with the uploaded files (the zip file in this case)
        assets = release_info.get('assets', []) # If the assets key is not found, it returns an empty list 

        # Match by filename
        local_filename = os.path.basename(self.app_zip) # os.basename() strips the file path and gives just the zip file 
        asset = next((a for a in assets if a['name'] == local_filename), None) # Iterates through all Github file names and finds the one that has the same name as the local file name 

        if asset is None:
            print(f'No asset named {local_filename} found in latest release.')
            return None

        # Download the asset's binary content
        download_url = asset['url']  # Every asset dict within the main dict has a url field, which is the API url for that specific asset
        download_headers = self.headers.copy()
        download_headers['Accept'] = 'application/octet-stream'

        # Get the data and provide a safeguard against failure 
        asset_response = requests.get(download_url, headers = download_headers, stream = True) # Stream keeps the connection open and downloads incremently 
        if asset_response.status_code != 200:
            print(f'Failed to download asset: {asset_response.text}')
            return None

        # Define the hashing object and get the hash of the local file 
        sha256 = hashlib.sha256()
        for chunk in asset_response.iter_content(chunk_size = 8192):
            sha256.update(chunk)
        return sha256.hexdigest()

    # Define a new function to check if the local and remote hashes are different, and if so, download the latest release
    def has_changed(self):

        # Get the local and remote hashes 
        local_hash = self.get_local_hash()
        remote_hash = self.get_remote_hash()

        if remote_hash is None:
            return None  # no comparable release yet, so go ahead

        # Define the changed variable 
        return local_hash != remote_hash
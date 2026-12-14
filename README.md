# Supermon and Allmon3 announcement-creation-and-management-of-cronjob entries
 Compatible with Supermon 6.1 through Supermon 8 and Allmon3  beginning with v1.9.1 for announcement creation and management of cron entries<br>
# WARNING...WARNING...WARNING
You will have the ability to create announcements that will play locally on YOUR node only or GLOBALLY on ALL CONNECTED NODES. It is YOUR responsibility to use this wisely and not to cause unwanted interference with other nodes. 

This works on rPi as well as dell wyse thin clients. if it has x86/amd or aarch or ARM64 architecture it should work. please let me know if it doesn't.
<br>
This feature was inspired by KD5FMU, Freddie Mac, the Ham Radio Crusader. His Audio_Convert and Playaudio script files are the basis for this feature.You do not need to install his versions before installing this as this will handle the install for its own needs. 


<img width="1465" height="746" alt="image" src="https://github.com/user-attachments/assets/e130075c-798a-4e56-8dd1-c07e3e7ccb5b" />
<img width="1167" height="847" alt="image" src="https://github.com/user-attachments/assets/4673ab49-37a4-4cbc-9546-8fff91ec2764" />



Supermon is NOT a requirement for this program to work. It WAS made for supermon first, but Allmon3 was added to it. 
So if you do not have Supermon 7.4+ installed, you will need to install apache2 to handle the scripts. Here is how you do that. You will NOT need to do this if Supermon7.4+ is installed as the apache2 handler will be installed with Supermon7.4+.  NOW TAKE NOTE: if you decide to install Supermon later, then you will need to run this installer again to update the control panel in Supermon for this to show up. 
Run these lines individually.

```
sudo apt update && sudo apt upgrade -y
sudo apt install apache2 libapache2-mod-php php php-common -y
sudo systemctl enable --now apache2

```




Here is how to install it:

You need to update for the new version for Allmon3 to work correctly. So...

```
sudo apt update && sudo apt upgrade -y
```
first lets get to s specific directory after you after started an SSH session into your node or from the terminal CLI if you like. 

```
cd /etc/asterisk/local
```

if the directory does not exist, lets create it

```
sudo mkdir /etc/asterisk/local
```

then switch to the directory

```
cd /etc/asterisk/local
```

Then lets download the installer script

```
sudo wget https://raw.githubusercontent.com/n5ad/announcement-manager/refs/heads/main/announcement_manager.sh
```
Then lets run the script using
```
sudo bash announcement_manager.sh
```
Then follow the promts.

The cronjobs are now stored in the user crontab and can now be seen at ``` sudo crontab -u www-data -e``` 
They no longer reside in the root crontab for security purposes. 

The cron table will only show the announcements that were created by this program. If you have announcements that you created by other means, they will not show up here.
You can also schedule announcements for non standard times such as running an announcement on the second tuesday of every month. Just follow the prompts when you schedule the announcement. 
You can also create an MP3 of your own voice and save that in the MP3 directory. This directory is user accessable via ssh and  you do not need any special permissions to place files there. 


Now you are good to go. 
